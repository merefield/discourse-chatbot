import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { action } from "@ember/object";
import AdminConfigAreaCard from "discourse/admin/components/admin-config-area-card";
import Form from "discourse/components/form";
import { popupAjaxError } from "discourse/lib/ajax-error";
import { eq } from "discourse/truth-helpers";
import { i18n } from "discourse-i18n";
import {
  formatJson,
  options,
  request,
} from "discourse/plugins/discourse-chatbot/discourse/lib/chatbot-mcp";

export default class McpEffective extends Component {
  @tracked preview;

  bands = options(["low", "medium", "high"]);
  data = { kind: "topic", band: "low" };
  kinds = options(["topic", "channel", "pm", "dm"]);

  @action
  async show(data) {
    try {
      this.preview = await request("effective", "POST", data);
    } catch (error) {
      this.preview = null;
      popupAjaxError(error);
    }
  }

  <template>
    <AdminConfigAreaCard
      @description="chatbot.mcp.effective_help"
      @heading="chatbot.mcp.effective"
    >
      <:content>
        <Form @data={{this.data}} @onSubmit={{this.show}} as |form values|>
          <form.Field
            @name="username"
            @title={{i18n "chatbot.mcp.username"}}
            @type="input"
            as |field|
          >
            <field.Control />
          </form.Field>
          <form.Field
            @name="band"
            @title={{i18n "chatbot.mcp.band"}}
            @type="select"
            @validation="required"
            as |field|
          >
            <field.Control @options={{this.bands}} />
          </form.Field>
          <form.Field
            @name="kind"
            @title={{i18n "chatbot.mcp.kind"}}
            @type="select"
            @validation="required"
            as |field|
          >
            <field.Control @options={{this.kinds}} />
          </form.Field>
          {{#if (eq values.kind "topic")}}
            <form.Field
              @name="category_id"
              @title={{i18n "chatbot.mcp.category_id"}}
              @type="category-chooser"
              @validation="required"
              as |field|
            >
              <field.Control />
            </form.Field>
          {{/if}}
          {{#if (eq values.kind "channel")}}
            <form.Field
              @name="channel_id"
              @title={{i18n "chatbot.mcp.channel_id"}}
              @type="select"
              @validation="required"
              as |field|
            >
              <field.Control @options={{@model.channels}} />
            </form.Field>
          {{/if}}
          <form.Field
            @name="query"
            @title={{i18n "chatbot.mcp.query"}}
            @type="input"
            as |field|
          >
            <field.Control />
          </form.Field>
          <form.Submit @label="chatbot.mcp.preview_audience" />
        </Form>
        {{#if this.preview}}
          <pre aria-live="polite" class="chatbot-mcp__effective">{{formatJson
              this.preview
            }}</pre>
        {{/if}}
      </:content>
    </AdminConfigAreaCard>
  </template>
}
