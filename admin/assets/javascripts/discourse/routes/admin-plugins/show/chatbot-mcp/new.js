import DiscourseRoute from "discourse/routes/discourse";
import { i18n } from "discourse-i18n";

export default class ChatbotMcpNewRoute extends DiscourseRoute {
  titleToken() {
    return i18n("chatbot.mcp.new");
  }
}
