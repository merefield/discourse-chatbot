export default {
  resource: "admin.adminPlugins.show",
  path: "/plugins",

  map() {
    this.route("chatbot-mcp", { path: "mcp" }, function () {
      this.route("new");
      this.route("edit", { path: "/:id/edit" });
      this.route("tools", { path: "/:id/tools" });
      this.route("binding", { path: "/:id/tools/:tool_id/:binding_id" });
    });
  },
};
