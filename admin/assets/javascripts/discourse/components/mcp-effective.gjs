import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { action } from "@ember/object";
import AdminConfigAreaCard from "discourse/admin/components/admin-config-area-card";
import Form from "discourse/components/form";
import { popupAjaxError } from "discourse/lib/ajax-error";
import { eq } from "discourse/truth-helpers";
import { i18n } from "discourse-i18n";
import {
  options,
  request,
} from "discourse/plugins/discourse-chatbot/discourse/lib/chatbot-mcp";

export default class McpEffective extends Component {
  @tracked preview;

  bands = options(["low", "medium", "high"]);
  data = { kind: "topic", band: "low" };
  kinds = options(["topic", "channel", "pm", "dm"]);

  get exclusions() {
    return Object.entries(this.preview.excluded).map(([name, reason]) => ({
      name,
      message: i18n(`chatbot.mcp.exclusions.${reason}`),
    }));
  }

  get summary() {
    const { band, selected, tokens } = this.preview;
    return i18n("chatbot.mcp.preview_summary", {
      band: band ? i18n(`chatbot.mcp.${band}`) : i18n("chatbot.mcp.none"),
      total: selected.length,
      tokens,
    });
  }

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
        <Form
          class="chatbot-mcp__audience"
          @data={{this.data}}
          @onSubmit={{this.show}}
          as |form values|
        >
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
          <section aria-live="polite" class="chatbot-mcp__effective">
            <p>{{this.summary}}</p>
            {{#if this.preview.required}}
              <p
                class={{if
                  this.preview.missing_requirement
                  "alert alert-error"
                }}
              >
                {{i18n
                  (if
                    this.preview.missing_requirement
                    "chatbot.mcp.missing_requirement"
                    "chatbot.mcp.first_lookup"
                  )
                  name=this.preview.required
                }}
              </p>
            {{/if}}
            <h4>{{i18n "chatbot.mcp.eligible"}}</h4>
            <ul class="chatbot-mcp__eligible">
              {{#each this.preview.selected as |name|}}
                <li><code>{{name}}</code></li>
              {{else}}
                <li>{{i18n "chatbot.mcp.none"}}</li>
              {{/each}}
            </ul>
            {{#if this.preview.local.length}}
              <h4>{{i18n "chatbot.mcp.local"}}</h4>
              <ul>
                {{#each this.preview.local as |name|}}
                  <li><code>{{name}}</code></li>
                {{/each}}
              </ul>
            {{/if}}
            {{#if this.exclusions.length}}
              <h4>{{i18n "chatbot.mcp.excluded"}}</h4>
              <ul class="chatbot-mcp__excluded">
                {{#each this.exclusions as |entry|}}
                  <li><code>{{entry.name}}</code> · {{entry.message}}</li>
                {{/each}}
              </ul>
            {{/if}}
            <p>{{i18n
                (if
                  this.preview.selector
                  "chatbot.mcp.selector_active"
                  "chatbot.mcp.selector_local"
                )
              }}</p>
          </section>
        {{/if}}
      </:content>
    </AdminConfigAreaCard>
  </template>
}
