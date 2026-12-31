import { i18n } from "discourse-i18n";
import { failureMessage } from "discourse/plugins/discourse-chatbot/discourse/lib/chatbot-mcp";

function serverLabel(data, servers) {
  const name = servers?.find((server) => server.id === data.server)?.name;
  return i18n("chatbot.mcp.call", {
    server: name || data.server,
    alias: data.alias,
  });
}

function metrics(data) {
  return i18n("chatbot.mcp.metrics", {
    duration: data.duration_ms ?? 0,
    bytes: data.raw_bytes ?? 0,
    results: data.results ?? 0,
    tokens: data.tokens ?? 0,
    dropped: data.dropped ?? 0,
  });
}

function reasonLabel(reason) {
  return i18n(`chatbot.mcp.truncation.${reason}`);
}

export default <template>
  <div class="chatbot-mcp__call">
    {{#if @data.server}}
      <strong>{{serverLabel @data @servers}}</strong>
    {{/if}}
    {{#if @data.failure}}
      <p class="alert alert-warning">{{failureMessage @data.failure}}</p>
    {{/if}}
    <p>{{metrics @data}}</p>
    {{#if @data.truncated}}
      <p>{{i18n "chatbot.mcp.truncated"}}</p>
      <ul>
        {{#each @data.truncation_reasons as |reason|}}
          <li>{{reasonLabel reason}}</li>
        {{/each}}
      </ul>
    {{/if}}
    {{#if @data.excerpt}}
      <pre>{{@data.excerpt}}</pre>
    {{/if}}
    {{#if @data.sources.length}}
      <strong>{{i18n "chatbot.mcp.sources"}}</strong>
      <ul>
        {{#each @data.sources as |source|}}
          <li><code>{{source}}</code></li>
        {{/each}}
      </ul>
    {{/if}}
  </div>
</template>
