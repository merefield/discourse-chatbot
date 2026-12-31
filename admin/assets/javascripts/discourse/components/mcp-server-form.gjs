import Component from "@glimmer/component";
import { action } from "@ember/object";
import { service } from "@ember/service";
import AdminConfigAreaCard from "discourse/admin/components/admin-config-area-card";
import Form from "discourse/components/form";
import { popupAjaxError } from "discourse/lib/ajax-error";
import { eq } from "discourse/truth-helpers";
import { i18n } from "discourse-i18n";
import McpSelect from "discourse/plugins/discourse-chatbot/discourse/components/mcp-select";
import {
  options,
  request,
  route,
} from "discourse/plugins/discourse-chatbot/discourse/lib/chatbot-mcp";

export default class McpServerForm extends Component {
  @service router;

  authModes = options(["none", "header"]);
  data = {
    enabled: false,
    timeout_seconds: 15,
    auth_mode: "none",
    header_name: "Authorization",
    scheme: "Bearer",
    ...this.args.model?.server,
    secret: "",
    clear: false,
  };

  @action
  async save(data) {
    const server = {
      name: data.name,
      endpoint: data.endpoint,
      enabled: !data.clear && Boolean(data.enabled),
      auth_mode: data.auth_mode,
      header_name: data.header_name,
      scheme: data.scheme ?? "",
      timeout_seconds: data.timeout_seconds,
    };
    if (data.clear || data.secret) {
      server.secret = data.clear ? "" : data.secret;
    }
    try {
      const id = this.data.id;
      await request(id ? `servers/${id}` : "servers", id ? "PUT" : "POST", {
        server,
      });
      this.router.transitionTo(route);
    } catch (error) {
      popupAjaxError(error);
    }
  }

  <template>
    <AdminConfigAreaCard
      @heading={{if this.data.id "chatbot.mcp.edit" "chatbot.mcp.new"}}
    >
      <:content>
        <Form
          class="chatbot-mcp__server-form"
          @data={{this.data}}
          @onSubmit={{this.save}}
          as |form values|
        >
          <form.Field
            @name="name"
            @title={{i18n "chatbot.mcp.name"}}
            @type="input"
            @validation="required"
            as |field|
          >
            <field.Control maxlength="100" />
          </form.Field>
          <form.Field
            @name="endpoint"
            @title={{i18n "chatbot.mcp.endpoint"}}
            @type="input-url"
            @validation="required"
            @description={{i18n "chatbot.mcp.endpoint_help"}}
            as |field|
          >
            <field.Control autocomplete="off" />
          </form.Field>
          <form.Field
            @name="timeout_seconds"
            @title={{i18n "chatbot.mcp.timeout_seconds"}}
            @type="input-number"
            @validation="required"
            as |field|
          >
            <field.Control max="15" min="1" />
          </form.Field>
          <McpSelect
            @form={{form}}
            @name="auth_mode"
            @title={{i18n "chatbot.mcp.auth_mode"}}
            @validation="required"
            @options={{this.authModes}}
          />
          {{#if (eq values.auth_mode "header")}}
            <form.Field
              @name="header_name"
              @title={{i18n "chatbot.mcp.header_name"}}
              @type="input"
              @validation="required"
              as |field|
            >
              <field.Control />
            </form.Field>
            <form.Field
              @name="scheme"
              @title={{i18n "chatbot.mcp.scheme"}}
              @type="input"
              @description={{i18n "chatbot.mcp.scheme_help"}}
              as |field|
            >
              <field.Control />
            </form.Field>
            <form.Field
              @name="secret"
              @title={{i18n "chatbot.mcp.secret"}}
              @type="input-password"
              @description={{i18n "chatbot.mcp.secret_help"}}
              as |field|
            >
              <field.Control autocomplete="new-password" />
            </form.Field>
            {{#if this.data.has_secret}}
              <form.Field
                @name="clear"
                @title={{i18n "chatbot.mcp.clear"}}
                @type="checkbox"
                as |field|
              >
                <field.Control />
              </form.Field>
            {{/if}}
          {{/if}}
          <form.Field
            @name="enabled"
            @title={{i18n "chatbot.mcp.enable_server"}}
            @type="checkbox"
            @description={{i18n "chatbot.mcp.enable_server_help"}}
            as |field|
          >
            <field.Control />
          </form.Field>
          <form.Submit @label="chatbot.mcp.save_server" />
        </Form>
      </:content>
    </AdminConfigAreaCard>
  </template>
}
