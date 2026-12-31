# frozen_string_literal: true

require "rails_helper"
require_relative "../support/mcp_helpers"

RSpec.describe "Chatbot MCP administration" do
  include DiscourseChatbot::McpHelpers

  fab!(:admin)
  fab!(:category, :category_with_definition)

  let(:dashboard) { PageObjects::Pages::ChatbotMcp.new }

  before do
    enable_mcp
    sign_in(admin)
  end

  it "saves a write-only server credential and controls discovery on a small screen" do
    resize_window(width: 390, height: 844) do
      dashboard.open.add_server
      form = dashboard.server_form
      form.field("name").fill_in("Help centre")
      form.field("endpoint").fill_in("https://a.example.org/mcp")
      form.field("auth_mode").select("header")
      form.field("secret").fill_in(SecureRandom.hex)
      form.submit
      expect(dashboard).to have_server("Help centre")
      dashboard.edit_server
      expect(dashboard.server_form.field("secret")).to have_value("")
      dashboard.server_form.field("enabled").check
      dashboard.server_form.submit
      expect(dashboard).to have_server_action("disable")
      dashboard.server_action("test_connection")
      expect(dashboard).to have_discovery_notice("Help centre")
      dashboard.server_action("disable")
      expect(dashboard).to have_server_action("enable")
      expect(DiscourseChatbot::Mcp::Server.find_by(name: "Help centre")).not_to be_enabled
    end
  end

  it "projects a reviewed field, pins a typed argument, and persists a category binding" do
    server = publish_server(tools: [second_definition])
    dashboard.open.manage_tools
    dashboard.add_binding
    form = dashboard.binding_form
    form.field("local_name").fill_in("mcp_manuals")
    form.field("purpose").fill_in("Find installation instructions")
    form.field("bands").select("low")
    form.field("category_ids").select(category.id)
    form.field("public_data").check
    form.field("exposed_inputs").select("term")
    server.tools.first.input_schema["properties"].keys.each_with_index do |name, index|
      next if name == "term"
      form.field("fixed_#{index}").fill_in(name == "collections" ? '["manuals"]' : "false")
    end
    form.field("max_results").fill_in("2")
    form.field("reviewed").check
    form.field("enabled").check
    dashboard.preview
    expect(dashboard).to have_preview("mcp_manuals")
    form.submit
    expect(dashboard).to have_binding("mcp_manuals")
    dashboard.toggle_binding("disable")
    expect(dashboard).to have_server_action("enable")
    dashboard.edit_binding("mcp_manuals")
    page.refresh
    expect(dashboard.binding_form.field("max_results")).to have_value("2")
    expect(dashboard.binding_form.field("enabled")).to be_unchecked
    binding = server.bindings.sole
    expect(binding.category_ids).to eq([category.id])
    expect(binding.fixed_arguments).to eq("collections" => ["manuals"], "include_archived" => false)
  end
end
