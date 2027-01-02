import BackButton from "discourse/components/back-button";
import McpCatalogue from "discourse/plugins/discourse-chatbot/discourse/components/mcp-catalogue";

export default <template>
  <section class="admin-detail chatbot-mcp">
    <BackButton
      @label="chatbot.mcp.back"
      @route="adminPlugins.show.chatbot-mcp"
    />
    <McpCatalogue @model={{@model}} />
  </section>
</template>
