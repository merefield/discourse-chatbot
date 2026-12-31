import Component from "@glimmer/component";
import { cached, tracked } from "@glimmer/tracking";
import { array, fn } from "@ember/helper";
import { action } from "@ember/object";
import { LinkTo } from "@ember/routing";
import { service } from "@ember/service";
import Form from "discourse/components/form";
import { popupAjaxError } from "discourse/lib/ajax-error";
import { and, not } from "discourse/truth-helpers";
import DButton from "discourse/ui-kit/d-button";
import DPageSubheader from "discourse/ui-kit/d-page-subheader";
import { i18n } from "discourse-i18n";
import McpSelect from "discourse/plugins/discourse-chatbot/discourse/components/mcp-select";
import McpTest from "discourse/plugins/discourse-chatbot/discourse/components/mcp-test";
import {
  fieldsFor,
  formatJson,
  options,
  request,
} from "discourse/plugins/discourse-chatbot/discourse/lib/chatbot-mcp";

const PAGE_SIZE = 25;

export default class McpCatalogue extends Component {
  @service dialog;
  @service router;

  @tracked filter = "all";
  @tracked page = 0;
  @tracked query = "";

  data = { filter: "all" };
  filters = options([
    "all",
    "discovered",
    "approved",
    "enabled",
    "unavailable",
  ]);

  @cached
  get filtered() {
    const { server, tools } = this.args.model;
    return tools
      .map((tool) => {
        const bindings = server.bindings.filter(
          (item) => item.tool_id === tool.id
        );
        const approved = bindings.some((item) => item.approved);
        const enabled = bindings.some((item) => item.enabled && item.approved);
        const unavailable = !tool.reviewable || (bindings.length && !approved);
        return {
          ...tool,
          approved,
          bindings,
          enabled,
          unavailable,
          discovered: !bindings.length,
          fields: fieldsFor(tool),
          hint: i18n(
            tool.annotations.readOnlyHint
              ? "chatbot.mcp.read_only"
              : "chatbot.mcp.unknown"
          ),
        };
      })
      .filter(
        (tool) =>
          (this.filter === "all" || tool[this.filter]) &&
          [
            tool.remote_name,
            tool.description,
            ...tool.bindings.map((binding) => binding.local_name),
          ].some((value) => value.toLowerCase().includes(this.query))
      );
  }

  get visible() {
    return this.filtered.slice(
      this.page * PAGE_SIZE,
      (this.page + 1) * PAGE_SIZE
    );
  }

  get selection() {
    return this.filtered
      .filter((tool) => tool.reviewable && !tool.bindings.length)
      .map(({ id, fingerprint }) => ({ id, fingerprint }));
  }

  get lastPage() {
    return (this.page + 1) * PAGE_SIZE >= this.filtered.length;
  }

  @action
  approve() {
    const selection = this.selection;
    this.dialog.confirm({
      message: i18n("chatbot.mcp.confirm_current", { count: selection.length }),
      didConfirm: () =>
        this.#change(`servers/${this.args.model.server.id}/approve`, "POST", {
          selection,
          reviewed: true,
        }),
    });
  }

  @action
  changePage(increment) {
    this.page += increment;
  }

  @action
  remove(binding) {
    this.dialog.deleteConfirm({
      message: i18n("chatbot.mcp.remove_binding", { name: binding.local_name }),
      didConfirm: () => this.#change(`bindings/${binding.id}`, "DELETE"),
    });
  }

  @action
  search({ query, filter }) {
    this.query = query?.toLowerCase().trim() || "";
    this.filter = filter;
    this.page = 0;
  }

  @action
  refresh() {
    return this.#change(`servers/${this.args.model.server.id}/refresh`, "POST");
  }

  @action
  toggle(binding) {
    return this.#change(`bindings/${binding.id}`, "PUT", {
      binding: { enabled: !binding.enabled },
    });
  }

  async #change(path, type, payload) {
    try {
      await request(path, type, payload);
      await this.router.refresh();
    } catch (error) {
      popupAjaxError(error);
    }
  }

  <template>
    <DPageSubheader
      @descriptionLabel={{i18n "chatbot.mcp.tools_help"}}
      @titleLabel={{@model.server.name}}
    />
    <Form @data={{this.data}} @onSubmit={{this.search}} as |form|>
      <form.Field
        @name="query"
        @title={{i18n "chatbot.mcp.search"}}
        @type="input-search"
        as |field|
      >
        <field.Control />
      </form.Field>
      <McpSelect
        @form={{form}}
        @name="filter"
        @title={{i18n "chatbot.mcp.filter"}}
        @validation="required"
        @options={{this.filters}}
      />
      <form.Submit @label="chatbot.mcp.apply_filter" />
    </Form>
    <div class="chatbot-mcp__actions">
      <DButton
        @action={{this.refresh}}
        @disabled={{not @model.server.enabled}}
        @label="chatbot.mcp.refresh"
      />
      <DButton
        @action={{this.approve}}
        @disabled={{not this.selection.length}}
        @label="chatbot.mcp.select_all"
      />
      <DButton
        @action={{fn this.changePage -1}}
        @disabled={{not this.page}}
        @label="chatbot.mcp.previous"
      />
      <DButton
        @action={{fn this.changePage 1}}
        @disabled={{this.lastPage}}
        @label="chatbot.mcp.next"
      />
    </div>
    <table class="d-table chatbot-mcp__catalogue">
      <thead class="d-table__head">
        <tr class="d-table__row">
          <th scope="col">{{i18n "chatbot.mcp.discovered"}}</th>
          <th scope="col">{{i18n "chatbot.mcp.bindings"}}</th>
        </tr>
      </thead>
      <tbody class="d-table__body">
        {{#each this.visible as |tool|}}
          <tr class="d-table__row">
            <td class="d-table__cell">
              <strong>{{tool.remote_name}}</strong>
              {{if tool.reviewable tool.hint (i18n "chatbot.mcp.unavailable")}}
              <p>{{tool.description}}</p>
              <ul>
                {{#each tool.fields as |argument|}}<li
                  >{{argument.name}}</li>{{/each}}
              </ul>
              <details>
                <summary>{{i18n
                    "chatbot.mcp.schema"
                    tokens=tool.tokens
                  }}</summary>
                <pre>{{formatJson tool.input_schema}}</pre>
                {{#if tool.output_schema}}<pre>{{formatJson
                      tool.output_schema
                    }}</pre>{{/if}}
                <pre>{{formatJson tool.annotations}}</pre>
              </details>
            </td>
            <td class="d-table__cell">
              {{#each tool.bindings as |binding|}}
                <div class="chatbot-mcp__binding">
                  <LinkTo
                    @models={{array @model.server.id tool.id binding.id}}
                    @route="adminPlugins.show.chatbot-mcp.binding"
                  >{{binding.local_name}}</LinkTo>
                  {{if
                    binding.approved
                    (i18n "chatbot.mcp.approved")
                    (i18n "chatbot.mcp.review")
                  }}
                  <div class="chatbot-mcp__actions">
                    <DButton
                      @action={{fn this.toggle binding}}
                      @disabled={{and
                        (not binding.enabled)
                        (not binding.approved)
                      }}
                      @label={{if
                        binding.enabled
                        "chatbot.mcp.disable"
                        "chatbot.mcp.enable"
                      }}
                    />
                    <DButton
                      @action={{fn this.remove binding}}
                      @label="chatbot.mcp.remove"
                    />
                  </div>
                  {{#if
                    (and binding.approved binding.enabled @model.server.enabled)
                  }}
                    <McpTest @binding={{binding}} />
                  {{/if}}
                </div>
              {{else}}
                <p>{{i18n "chatbot.mcp.no_approval"}}</p>
              {{/each}}
              {{#if tool.reviewable}}
                <LinkTo
                  class="chatbot-mcp__add"
                  @models={{array @model.server.id tool.id "new"}}
                  @route="adminPlugins.show.chatbot-mcp.binding"
                >{{i18n "chatbot.mcp.add_binding"}}</LinkTo>
              {{/if}}
            </td>
          </tr>
        {{else}}
          <tr class="d-table__row"><td class="d-table__cell" colspan="2">{{i18n
                "chatbot.mcp.no_tools"
              }}</td></tr>
        {{/each}}
      </tbody>
    </table>
  </template>
}
