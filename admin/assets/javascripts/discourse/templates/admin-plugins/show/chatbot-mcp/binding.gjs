import BackButton from "discourse/components/back-button";
import McpBindingForm from "discourse/plugins/discourse-chatbot/discourse/components/mcp-binding-form";

export default <template>
  <section class="admin-detail chatbot-mcp">
    <BackButton
      @label="chatbot.mcp.back"
      @route="adminPlugins.show.chatbot-mcp"
    />
    <McpBindingForm @model={{@model}} />
  </section>
</template>
