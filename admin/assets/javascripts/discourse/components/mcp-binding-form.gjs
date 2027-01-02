import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { action } from "@ember/object";
import { service } from "@ember/service";
import AdminConfigAreaCard from "discourse/admin/components/admin-config-area-card";
import Form from "discourse/components/form";
import { extractError } from "discourse/lib/ajax-error";
import DButton from "discourse/ui-kit/d-button";
import { i18n } from "discourse-i18n";
import McpSelect from "discourse/plugins/discourse-chatbot/discourse/components/mcp-select";
import {
  fieldsFor,
  formatJson,
  options,
  request,
  route,
} from "discourse/plugins/discourse-chatbot/discourse/lib/chatbot-mcp";

const PATHS = ["collection", "title", "text", "url"];

export default class McpBindingForm extends Component {
  @service router;

  @tracked error;
  @tracked preview;

  bands = options(["low", "medium", "high"]);
  fields = fieldsFor(this.args.model.tool).map((field, index) => ({
    ...field,
    key: `fixed_${index}`,
  }));
  data = this.#initialValues();
  removedFixedInputs = Object.keys(
    this.args.model.binding?.fixed_arguments || {}
  ).filter((id) => !this.#hasField(id));

  @action
  async save(values) {
    await this.#submit(values, false);
  }

  @action
  async showPreview(values) {
    await this.#submit(values, true);
  }

  #hasField(id) {
    return Object.hasOwn(
      this.args.model.tool.input_schema.properties || {},
      id
    );
  }

  #initialValues() {
    const { binding } = this.args.model;
    const data = {
      enabled: false,
      public_data: false,
      priority: 0,
      max_calls: 3,
      max_results: 4,
      max_result_tokens: 1500,
      bands: [],
      category_ids: [],
      channel_ids: [],
      group_ids: [],
      ...binding,
      ...binding?.result_mapping,
      exposed_inputs: (binding?.exposed_inputs || []).filter((id) =>
        this.#hasField(id)
      ),
      discard_removed: false,
      reviewed: false,
    };
    for (const field of this.fields) {
      if (Object.hasOwn(binding?.fixed_arguments || {}, field.id)) {
        data[field.key] = JSON.stringify(binding.fixed_arguments[field.id]);
      }
    }
    return data;
  }

  #payload(values) {
    const { binding, tool } = this.args.model;
    const fixed = this.fields.filter((field) => values[field.key]?.trim());
    const fixedArguments = Object.fromEntries(
      fixed.map((field) => [field.id, JSON.parse(values[field.key])])
    );
    const mapping = Object.fromEntries(
      PATHS.filter((path) => values[path]?.trim()).map((path) => [
        path,
        values[path].trim(),
      ])
    );
    if (values.fallback) {
      mapping.fallback = true;
    }
    return {
      id: binding?.id,
      reviewed: values.reviewed,
      discarded_fixed_inputs: values.discard_removed
        ? this.removedFixedInputs
        : [],
      fingerprint: tool.fingerprint,
      binding: {
        tool_id: tool.id,
        local_name: binding?.local_name || values.local_name,
        purpose: values.purpose,
        keywords: values.keywords || "",
        priority: Number(values.priority),
        enabled: Boolean(values.enabled),
        public_data: Boolean(values.public_data),
        allow_prefetch: Boolean(values.allow_prefetch),
        allow_pm: Boolean(values.allow_pm),
        allow_dm: Boolean(values.allow_dm),
        category_ids: (values.category_ids || []).map(Number),
        channel_ids: (values.channel_ids || []).map(Number),
        group_ids: (values.group_ids || []).map(Number),
        bands: values.bands || [],
        exposed_inputs: values.exposed_inputs || [],
        fixed_arguments: fixedArguments,
        result_mapping: mapping,
        max_calls: Number(values.max_calls),
        max_results: Number(values.max_results),
        max_result_tokens: Number(values.max_result_tokens),
      },
    };
  }

  async #submit(values, preview) {
    this.error = null;
    this.preview = null;
    if (this.removedFixedInputs.length && !values.discard_removed) {
      this.error = i18n("chatbot.mcp.confirm_removal");
      return;
    }
    try {
      const payload = this.#payload(values);
      if (preview) {
        this.preview = await request("bindings/preview", "POST", payload);
        return;
      }
      if (!payload.reviewed) {
        this.error = i18n("chatbot.mcp.review");
        return;
      }
      const id = payload.id;
      await request(
        id ? `bindings/${id}` : "bindings",
        id ? "PUT" : "POST",
        payload
      );
      this.router.transitionTo(`${route}.tools`, this.args.model.server.id);
    } catch (error) {
      this.error =
        error instanceof SyntaxError
          ? i18n("chatbot.mcp.invalid_json")
          : extractError(error);
    }
  }

  <template>
    <AdminConfigAreaCard @heading="chatbot.mcp.binding">
      <:content>
        <p>{{@model.server.name}} · <code>{{@model.tool.remote_name}}</code></p>
        <details>
          <summary>{{i18n
              "chatbot.mcp.schema"
              tokens=@model.tool.tokens
            }}</summary>
          <pre>{{formatJson @model.tool.input_schema}}</pre>
          {{#if @model.tool.output_schema}}<pre>{{formatJson
                @model.tool.output_schema
              }}</pre>{{/if}}
          <pre>{{formatJson @model.tool.annotations}}</pre>
        </details>
        <Form
          class="chatbot-mcp__binding-form"
          @data={{this.data}}
          @onSubmit={{this.save}}
          as |form values|
        >
          <form.Fieldset @title={{i18n "chatbot.mcp.identity"}}>
            {{#if @model.binding}}
              <code>{{@model.binding.local_name}}</code>
            {{else}}
              <form.Field
                @name="local_name"
                @title={{i18n "chatbot.mcp.local_name"}}
                @type="input"
                @validation="required"
                @description={{i18n "chatbot.mcp.local_name_help"}}
                as |field|
              >
                <field.Control maxlength="64" />
              </form.Field>
            {{/if}}
            <form.Field
              @name="purpose"
              @title={{i18n "chatbot.mcp.purpose"}}
              @type="textarea"
              @validation="required"
              @description={{i18n "chatbot.mcp.purpose_help"}}
              as |field|
            >
              <field.Control maxlength="512" />
            </form.Field>
            <form.Field
              @name="keywords"
              @title={{i18n "chatbot.mcp.keywords"}}
              @type="input"
              as |field|
            >
              <field.Control />
            </form.Field>
            <form.Field
              @name="priority"
              @title={{i18n "chatbot.mcp.priority"}}
              @type="input-number"
              as |field|
            >
              <field.Control max="1000" min="-1000" />
            </form.Field>
          </form.Fieldset>
          <form.Fieldset @title={{i18n "chatbot.mcp.audience"}}>
            <McpSelect
              @form={{form}}
              @name="bands"
              @title={{i18n "chatbot.mcp.bands"}}
              @multiple={{true}}
              @options={{this.bands}}
            />
            <McpSelect
              @form={{form}}
              @name="category_ids"
              @title={{i18n "chatbot.mcp.category_ids"}}
              @category={{true}}
              @multiple={{true}}
            />
            <McpSelect
              @form={{form}}
              @name="channel_ids"
              @title={{i18n "chatbot.mcp.channel_ids"}}
              @multiple={{true}}
              @options={{@model.channels}}
            />
            <McpSelect
              @form={{form}}
              @name="group_ids"
              @title={{i18n "chatbot.mcp.group_ids"}}
              @description={{i18n "chatbot.mcp.group_ids_help"}}
              @multiple={{true}}
              @options={{@model.groups}}
            />
            <form.Field
              @name="public_data"
              @title={{i18n "chatbot.mcp.public_data"}}
              @type="checkbox"
              @description={{i18n "chatbot.mcp.public_data_help"}}
              as |field|
            >
              <field.Control />
            </form.Field>
            <form.Field
              @name="allow_pm"
              @title={{i18n "chatbot.mcp.allow_pm"}}
              @type="checkbox"
              as |field|
            >
              <field.Control />
            </form.Field>
            <form.Field
              @name="allow_dm"
              @title={{i18n "chatbot.mcp.allow_dm"}}
              @type="checkbox"
              as |field|
            >
              <field.Control />
            </form.Field>
          </form.Fieldset>
          <form.Fieldset @title={{i18n "chatbot.mcp.input"}}>
            {{#if this.removedFixedInputs.length}}
              <p>{{i18n "chatbot.mcp.removed_fixed_inputs"}}</p>
              <ul>
                {{#each this.removedFixedInputs as |name|}}
                  <li><code>{{name}}</code></li>
                {{/each}}
              </ul>
              <form.Field
                @name="discard_removed"
                @title={{i18n "chatbot.mcp.discard_removed"}}
                @type="checkbox"
                as |field|
              >
                <field.Control />
              </form.Field>
            {{/if}}
            <McpSelect
              @form={{form}}
              @name="exposed_inputs"
              @title={{i18n "chatbot.mcp.exposed_inputs"}}
              @multiple={{true}}
              @options={{this.fields}}
            />
            <form.Field
              @name="allow_prefetch"
              @title={{i18n "chatbot.mcp.prefetch"}}
              @type="checkbox"
              @description={{i18n "chatbot.mcp.prefetch_help"}}
              as |field|
            >
              <field.Control />
            </form.Field>
            <p>{{i18n "chatbot.mcp.fixed_help"}}</p>
            {{#each this.fields as |field|}}
              <form.Field
                @name={{field.key}}
                @title={{field.name}}
                @type="input"
                as |entry|
              >
                <entry.Control autocomplete="off" />
              </form.Field>
            {{/each}}
          </form.Fieldset>
          <form.Fieldset @title={{i18n "chatbot.mcp.results"}}>
            <p>{{i18n "chatbot.mcp.mapping_help"}}</p>
            <form.Field
              @name="collection"
              @title={{i18n "chatbot.mcp.path_collection"}}
              @type="input"
              as |field|
            >
              <field.Control />
            </form.Field>
            <form.Field
              @name="title"
              @title={{i18n "chatbot.mcp.path_title"}}
              @type="input"
              as |field|
            >
              <field.Control />
            </form.Field>
            <form.Field
              @name="text"
              @title={{i18n "chatbot.mcp.path_text"}}
              @type="input"
              as |field|
            >
              <field.Control />
            </form.Field>
            <form.Field
              @name="url"
              @title={{i18n "chatbot.mcp.path_url"}}
              @type="input"
              as |field|
            >
              <field.Control />
            </form.Field>
            <form.Field
              @name="fallback"
              @title={{i18n "chatbot.mcp.fallback"}}
              @type="checkbox"
              as |field|
            >
              <field.Control />
            </form.Field>
            <form.Field
              @name="max_results"
              @title={{i18n "chatbot.mcp.max_results"}}
              @type="input-number"
              @validation="required"
              as |field|
            >
              <field.Control max="20" min="1" />
            </form.Field>
            <form.Field
              @name="max_result_tokens"
              @title={{i18n "chatbot.mcp.max_result_tokens"}}
              @type="input-number"
              @validation="required"
              as |field|
            >
              <field.Control max="8000" min="64" />
            </form.Field>
            <form.Field
              @name="max_calls"
              @title={{i18n "chatbot.mcp.max_calls"}}
              @type="input-number"
              @validation="required"
              as |field|
            >
              <field.Control max="16" min="1" />
            </form.Field>
          </form.Fieldset>
          <form.Field
            @name="reviewed"
            @title={{i18n "chatbot.mcp.reviewed"}}
            @type="checkbox"
            as |field|
          >
            <field.Control />
          </form.Field>
          <form.Field
            @name="enabled"
            @title={{i18n "chatbot.mcp.enabled"}}
            @type="checkbox"
            as |field|
          >
            <field.Control />
          </form.Field>
          <div class="chatbot-mcp__actions">
            <DButton
              class="chatbot-mcp__preview"
              @action={{fn this.showPreview values}}
              @label="chatbot.mcp.preview"
            />
            <form.Submit @label="chatbot.mcp.save_binding" />
          </div>
          {{#if this.error}}<p
              class="alert alert-error"
              role="alert"
            >{{this.error}}</p>{{/if}}
          {{#if this.preview}}
            <div aria-live="polite" class="chatbot-mcp__definition">
              <p>{{i18n "chatbot.mcp.estimate" tokens=this.preview.tokens}}</p>
              <pre>{{formatJson this.preview.definition}}</pre>
            </div>
          {{/if}}
        </Form>
      </:content>
    </AdminConfigAreaCard>
  </template>
}
