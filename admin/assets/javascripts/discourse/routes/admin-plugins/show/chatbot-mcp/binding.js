import DiscourseRoute from "discourse/routes/discourse";
import { i18n } from "discourse-i18n";
import { request } from "discourse/plugins/discourse-chatbot/discourse/lib/chatbot-mcp";

export default class ChatbotMcpBindingRoute extends DiscourseRoute {
  async model({ id, tool_id, binding_id }) {
    const data = await request(`servers/${id}`);
    const tool = data.tools.find((entry) => entry.id === Number(tool_id));
    const binding = data.server.bindings.find(
      (entry) => entry.id === Number(binding_id)
    );
    if (!tool || (binding_id !== "new" && binding?.tool_id !== tool.id)) {
      throw new Error(i18n("chatbot.mcp.not_found"));
    }
    return { ...data, tool, binding };
  }

  titleToken() {
    return i18n("chatbot.mcp.binding");
  }
}
