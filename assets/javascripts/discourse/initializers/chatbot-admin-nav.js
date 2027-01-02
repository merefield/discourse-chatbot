import { withPluginApi } from "discourse/lib/plugin-api";

export default {
  name: "chatbot-admin-nav",

  initialize(container) {
    if (!container.lookup("service:current-user")?.admin) {
      return;
    }

    withPluginApi((api) => {
      api.addAdminPluginConfigurationNav("discourse-chatbot", [
        {
          label: "chatbot.mcp.title",
          route: "adminPlugins.show.chatbot-mcp",
          description: "chatbot.mcp.description",
        },
      ]);
    });
  },
};
