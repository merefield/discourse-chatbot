import McpDashboard from "discourse/plugins/discourse-chatbot/discourse/components/mcp-dashboard";

export default <template>
  <section class="admin-detail chatbot-mcp">

    <McpDashboard @model={{@model}} />
  </section>
</template>
