import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { action } from "@ember/object";
import { LinkTo } from "@ember/routing";
import { service } from "@ember/service";
import AdminConfigAreaCard from "discourse/admin/components/admin-config-area-card";
import AdminConfigAreaEmptyList from "discourse/admin/components/admin-config-area-empty-list";
import { popupAjaxError } from "discourse/lib/ajax-error";
import { and, eq, not, or } from "discourse/truth-helpers";
import DButton from "discourse/ui-kit/d-button";
import DPageSubheader from "discourse/ui-kit/d-page-subheader";
import { i18n } from "discourse-i18n";
import McpCall from "discourse/plugins/discourse-chatbot/discourse/components/mcp-call";
import McpEffective from "discourse/plugins/discourse-chatbot/discourse/components/mcp-effective";
import McpPolicies from "discourse/plugins/discourse-chatbot/discourse/components/mcp-policies";
import {
  failureMessage,
  formatJson,
  request,
} from "discourse/plugins/discourse-chatbot/discourse/lib/chatbot-mcp";

function status(server) {
  return i18n(`chatbot.mcp.status.${server.status}`);
}

function timeLabel(value) {
  return value ? new Date(value).toLocaleString() : i18n("chatbot.mcp.none");
}

function eventLabel(entry) {
  const { details } = entry;
  const time = timeLabel(entry.created_at);
  if (entry.action === "turn") {
    return i18n("chatbot.mcp.turn", {
      time,
      selected: details.selected_count,
      excluded: details.excluded_count,
      peak: details.peak_input,
      retained: details.evidence_tokens,
    });
  }
  return i18n("chatbot.mcp.change", {
    time,
    action: i18n(`chatbot.mcp.actions.${entry.action}`),
    id: details.id,
    kind: i18n(`chatbot.mcp.records.${details.kind}`),
  });
}

function names(ids, records) {
  return (
    ids
      .map((id) => records.find((record) => record.id === id)?.name ?? id)
      .join(", ") || "–"
  );
}

function scopeLabel(binding, model, categories) {
  return i18n("chatbot.mcp.scope", {
    bands:
      binding.bands.map((band) => i18n(`chatbot.mcp.${band}`)).join(", ") ||
      "–",
    areas: names(binding.category_ids, categories),
    channels: names(binding.channel_ids, model.channels),
    groups: names(binding.group_ids, model.groups),
    pm: i18n(binding.allow_pm ? "yes" : "no"),
    dm: i18n(binding.allow_dm ? "yes" : "no"),
  });
}

export default class McpDashboard extends Component {
  @service dialog;
  @service router;
  @service site;

  @tracked notice;

  @action
  async refresh(server) {
    try {
      await request(`servers/${server.id}/refresh`, "POST");
      this.notice = i18n("chatbot.mcp.queued", { name: server.name });
      await this.reload();
    } catch (error) {
      popupAjaxError(error);
    }
  }

  @action
  async reload() {
    await this.router.refresh();
  }

  @action
  remove(server) {
    this.dialog.deleteConfirm({
      message: i18n("chatbot.mcp.delete_warning", { name: server.name }),
      didConfirm: async () => {
        try {
          await request(`servers/${server.id}`, "DELETE");
          await this.reload();
        } catch (error) {
          popupAjaxError(error);
        }
      },
    });
  }

  @action
  async toggle(server) {
    try {
      await request(`servers/${server.id}`, "PUT", {
        server: { enabled: !server.enabled },
      });
      await this.reload();
    } catch (error) {
      popupAjaxError(error);
    }
  }

  <template>
    <DPageSubheader
      @descriptionLabel={{i18n "chatbot.mcp.description"}}
      @titleLabel={{i18n "chatbot.mcp.title"}}
    >
      <:actions as |actions|>
        {{#if @model.servers.length}}
          <actions.Primary
            class="chatbot-mcp__new"
            @icon="plus"
            @label="chatbot.mcp.new"
            @route="adminPlugins.show.chatbot-mcp.new"
          />
        {{/if}}
      </:actions>
    </DPageSubheader>
    {{#unless @model.enabled}}
      <p class="alert alert-info">{{i18n "chatbot.mcp.disabled"}}</p>
    {{/unless}}
    <div class="chatbot-mcp__actions">
      <LinkTo @route="adminPlugins.show.settings">{{i18n
          "chatbot.mcp.budgets"
        }}</LinkTo>
      <DButton
        @action={{this.reload}}
        @icon="rotate"
        @label="chatbot.mcp.reload"
      />
    </div>
    <p role="status">{{this.notice}}</p>
    {{#each @model.servers as |server|}}
      <AdminConfigAreaCard
        class="chatbot-mcp__server"
        @translatedHeading={{server.name}}
      >
        <:headerAction>
          <LinkTo
            @model={{server.id}}
            @route="adminPlugins.show.chatbot-mcp.tools"
          >{{i18n "chatbot.mcp.tools"}}</LinkTo>
        </:headerAction>
        <:content>
          <p><strong>{{status server}}</strong> · {{server.endpoint}}</p>
          <p>{{i18n
              "chatbot.mcp.sync"
              version=(if
                server.protocol_version
                server.protocol_version
                (i18n "chatbot.mcp.none")
              )
              last=(timeLabel server.synced_at)
              next=(timeLabel server.next_refresh_at)
            }}</p>
          <p>{{i18n
              "chatbot.mcp.counts"
              total=server.discovered
              approved=server.approved
              unavailable=server.unavailable
              changed=server.changed
              tokens=server.schema_tokens
            }}</p>
          {{#if server.last_duration_ms}}
            <p>{{i18n
                "chatbot.mcp.timing"
                duration=server.last_duration_ms
                bytes=server.last_bytes
              }}</p>
          {{/if}}
          {{#if (or server.last_error (eq server.status "backoff"))}}
            <p class="alert alert-warning">
              {{#if server.last_error}}{{failureMessage
                  server.last_error
                }}{{/if}}
              {{#if (eq server.status "backoff")}}
                {{i18n "chatbot.mcp.retry" time=(timeLabel server.retry_at)}}
              {{/if}}</p>
          {{/if}}
          {{#each server.bindings as |binding|}}
            <p>
              <code>{{binding.local_name}}</code>
              {{if
                (and server.enabled binding.enabled binding.approved)
                (i18n "chatbot.mcp.enabled")
                (i18n "chatbot.mcp.status.disabled")
              }}
              {{scopeLabel binding @model this.site.categories}}
            </p>
          {{/each}}
          <div class="chatbot-mcp__actions">
            <LinkTo
              @model={{server.id}}
              @route="adminPlugins.show.chatbot-mcp.edit"
            >{{i18n "chatbot.mcp.edit"}}</LinkTo>
            <DButton
              @action={{fn this.toggle server}}
              @label={{if
                server.enabled
                "chatbot.mcp.disable"
                "chatbot.mcp.enable"
              }}
            />
            <DButton
              @action={{fn this.refresh server}}
              @disabled={{or
                (not server.enabled)
                (not @model.enabled)
                (eq server.status "backoff")
              }}
              @label="chatbot.mcp.test_connection"
            />
            <DButton
              class="btn-danger"
              @action={{fn this.remove server}}
              @label="chatbot.mcp.delete"
            />
          </div>
        </:content>
      </AdminConfigAreaCard>
    {{else}}
      <AdminConfigAreaEmptyList
        @ctaClass="chatbot-mcp__new"
        @ctaLabel="chatbot.mcp.new"
        @ctaRoute="adminPlugins.show.chatbot-mcp.new"
        @emptyLabel="chatbot.mcp.empty"
      />
    {{/each}}
    <McpEffective @model={{@model}} />
    <McpPolicies @model={{@model}} @reload={{this.reload}} />
    <details>
      <summary>{{i18n "chatbot.mcp.diagnostics"}}</summary>
      {{#each @model.events as |entry|}}
        <details>
          <summary>{{eventLabel entry}}</summary>
          {{#each entry.details.calls as |call|}}
            <McpCall @data={{call}} @servers={{@model.servers}} />
          {{/each}}
          <pre>{{formatJson entry}}</pre>
        </details>
      {{/each}}
    </details>
  </template>
}
