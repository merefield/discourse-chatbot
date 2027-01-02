import DiscourseRoute from "discourse/routes/discourse";
import { i18n } from "discourse-i18n";
import { request } from "discourse/plugins/discourse-chatbot/discourse/lib/chatbot-mcp";

export default class ChatbotMcpEditRoute extends DiscourseRoute {
  model({ id }) {
    return request(`servers/${id}`);
  }

  titleToken() {
    return i18n("chatbot.mcp.edit");
  }
}
