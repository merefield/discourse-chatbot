import BackButton from "discourse/components/back-button";
import McpServerForm from "discourse/plugins/discourse-chatbot/discourse/components/mcp-server-form";

export default <template>
  <section class="admin-detail chatbot-mcp">
    <BackButton
      @label="chatbot.mcp.back"
      @route="adminPlugins.show.chatbot-mcp"
    />
    <McpServerForm @model={{@model}} />
  </section>
</template>
