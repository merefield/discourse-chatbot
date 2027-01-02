import { ajax } from "discourse/lib/ajax";
import { i18n } from "discourse-i18n";

export const route = "adminPlugins.show.chatbot-mcp";

export function request(path, type = "GET", data) {
  return ajax(`/chatbot/admin/mcp/${path}.json`, {
    type,
    contentType: "application/json",
    data: data && JSON.stringify(data),
  });
}

export function options(values) {
  return values.map((id) => ({ id, name: i18n(`chatbot.mcp.${id}`) }));
}

export function formatJson(data) {
  return JSON.stringify(data, null, 2);
}

export function failureMessage(code) {
  return i18n(`chatbot.mcp.failures.${code}`);
}

export function fieldsFor(tool) {
  const schema = tool.input_schema;
  return Object.entries(schema.properties || {}).map(([id, spec]) => ({
    id,
    name: i18n("chatbot.mcp.field", {
      name: id,
      type: spec.type || spec.$ref || i18n("chatbot.mcp.composite"),
      presence: i18n(
        schema.required?.includes(id)
          ? "chatbot.mcp.required"
          : "chatbot.mcp.optional"
      ),
    }),
  }));
}
