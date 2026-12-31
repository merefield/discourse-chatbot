import Component from "@glimmer/component";
import { fn } from "@ember/helper";
import { action } from "@ember/object";
import { service } from "@ember/service";
import AdminConfigAreaCard from "discourse/admin/components/admin-config-area-card";
import Form from "discourse/components/form";
import { popupAjaxError } from "discourse/lib/ajax-error";
import DButton from "discourse/ui-kit/d-button";
import { i18n } from "discourse-i18n";
import {
  options,
  request,
} from "discourse/plugins/discourse-chatbot/discourse/lib/chatbot-mcp";

export default class McpPolicies extends Component {
  @service dialog;
  @service site;

  data = { mode: "required" };
  modes = options(["required", "strict"]);

  get targets() {
    return [
      ...this.args.model.servers.flatMap((server) =>
        server.bindings
          .filter(
            (binding) => server.enabled && binding.approved && binding.enabled
          )
          .map((binding) => ({
            id: String(binding.id),
            name: binding.local_name,
          }))
      ),
      ...this.args.model.local_tools.map((name) => ({
        id: `local:${name}`,
        name,
      })),
    ];
  }

  get rules() {
    return this.args.model.policies.map((policy) => ({
      ...policy,
      description: i18n("chatbot.mcp.rule", {
        target:
          policy.local_name ||
          this.targets.find((item) => item.id === String(policy.binding_id))
            ?.name ||
          i18n("chatbot.mcp.status.disabled"),
        area:
          this.site.categories.find(
            (category) => category.id === policy.category_id
          )?.name ||
          policy.category_id ||
          i18n("chatbot.mcp.all"),
        mode: i18n(`chatbot.mcp.${policy.mode}`),
      }),
    }));
  }

  @action
  remove(id) {
    this.dialog.deleteConfirm({
      message: i18n("chatbot.mcp.remove_policy"),
      didConfirm: async () => {
        try {
          await request(`policies/${id}`, "DELETE");
          await this.args.reload();
        } catch (error) {
          popupAjaxError(error);
        }
      },
    });
  }

  @action
  async save({ category_id, target, mode }) {
    const category = Number(category_id || 0);
    const existing = this.rules.find((rule) => rule.category_id === category);
    const local = target.startsWith("local:");
    try {
      await request(
        existing ? `policies/${existing.id}` : "policies",
        existing ? "PUT" : "POST",
        {
          policy: {
            category_id: category,
            binding_id: local ? null : Number(target),
            local_name: local ? target.slice(6) : null,
            mode,
          },
        }
      );
      await this.args.reload();
    } catch (error) {
      popupAjaxError(error);
    }
  }

  <template>
    <AdminConfigAreaCard
      @description="chatbot.mcp.policies_help"
      @heading="chatbot.mcp.policies"
    >
      <:content>
        {{#each this.rules as |rule|}}
          <div class="chatbot-mcp__actions">
            {{rule.description}}
            <DButton
              @action={{fn this.remove rule.id}}
              @label="chatbot.mcp.remove"
            />
          </div>
        {{/each}}
        <Form
          class="chatbot-mcp__policy"
          @data={{this.data}}
          @onSubmit={{this.save}}
          as |form|
        >
          <form.Field
            @name="category_id"
            @title={{i18n "chatbot.mcp.category_policy"}}
            @type="category-chooser"
            as |field|
          >
            <field.Control />
          </form.Field>
          <form.Field
            @name="target"
            @title={{i18n "chatbot.mcp.target"}}
            @type="select"
            @validation="required"
            as |field|
          >
            <field.Control @options={{this.targets}} />
          </form.Field>
          <form.Field
            @name="mode"
            @title={{i18n "chatbot.mcp.mode"}}
            @type="select"
            @validation="required"
            as |field|
          >
            <field.Control @options={{this.modes}} />
          </form.Field>
          <form.Submit @label="chatbot.mcp.save_policy" />
        </Form>
      </:content>
    </AdminConfigAreaCard>
  </template>
}
