import DiscourseRoute from "discourse/routes/discourse";
import { i18n } from "discourse-i18n";
import { request } from "discourse/plugins/discourse-chatbot/discourse/lib/chatbot-mcp";

export default class ChatbotMcpIndexRoute extends DiscourseRoute {
  model() {
    return request("servers");
  }

  titleToken() {
    return i18n("chatbot.mcp.index");
  }
}
