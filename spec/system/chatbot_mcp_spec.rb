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
    dashboard.choose_binding_value("bands", "low")
    dashboard.choose_binding_value("category_ids", category.id)
    form.field("public_data").check
    dashboard.choose_binding_value("exposed_inputs", "term")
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

  def publish_lookup(server, name, categories, fixed: {}, group: nil)
    dashboard.add_binding("search")
    form = dashboard.binding_form
    form.field("local_name").fill_in(name)
    form.field("purpose").fill_in("Find documentation for #{name}")
    %w[low medium high].each { |band| dashboard.choose_binding_value("bands", band) }
    categories.each { |area| dashboard.choose_binding_value("category_ids", area.id) }
    if group
      dashboard.choose_binding_value("group_ids", group.id)
    else
      form.field("public_data").check
    end
    tool = server.tools.find_by!(remote_name: "search")
    tool
      .input_schema
      .fetch("properties")
      .keys
      .each_with_index do |field, index|
        if fixed.key?(field)
          form.field("fixed_#{index}").fill_in(fixed.fetch(field).to_json)
        else
          dashboard.choose_binding_value("exposed_inputs", field)
        end
      end
    paths =
      fixed.empty? ? %w[matches heading excerpt href] : %w[data.items label passage source.link]
    %w[collection title text url].zip(paths).each { |field, path| form.field(field).fill_in(path) }
    form.field("reviewed").check
    form.field("enabled").check
    form.submit
    expect(dashboard).to have_binding(name)
  end

  it "publishes separate uses of two search tools and previews a member in public and restricted areas" do
    support = Fabricate(:group)
    support.add(admin)
    SiteSetting.chatbot_high_trust_groups = support.id.to_s
    product = Fabricate(:category_with_definition)
    restricted = Fabricate(:private_category, group: support)
    first =
      publish_server(
        name: "Help centre",
        endpoint: "https://a.example.org/mcp",
        tools: [definition, definition("fetch")],
      )
    second =
      publish_server(
        name: "Library",
        endpoint: "https://b.example.org/tools/mcp/",
        tools: [second_definition],
      )
    dashboard.open.manage_tools(first)
    publish_lookup(first, "mcp_help", [category])
    dashboard.back_to_servers
    dashboard.manage_tools(second)
    publish_lookup(
      second,
      "mcp_manuals",
      [product],
      fixed: {
        "collections" => ["manuals"],
        "include_archived" => false,
      },
    )
    publish_lookup(
      second,
      "mcp_policies",
      [product, restricted],
      fixed: {
        "collections" => ["policies"],
        "include_archived" => false,
      },
      group: support,
    )
    dashboard.back_to_servers
    policy = dashboard.policy_form
    dashboard.choose_category(policy, product)
    policy.field("target").select(second.bindings.find_by!(local_name: "mcp_manuals").id.to_s)
    policy.field("mode").select("strict")
    policy.submit
    expect(dashboard).to have_lookup_rule(product, "mcp_manuals", "strict")
    expect(DiscourseChatbot::Mcp::Policy.find_by!(category_id: product.id)).to be_strict
    form = dashboard.audience_form
    form.field("username").fill_in(admin.username)
    dashboard.choose_category(form, product)
    form.submit
    expect(dashboard).to have_first_lookup("mcp_manuals")
    expect(dashboard).to have_eligible_tool("mcp_manuals")
    expect(dashboard).to have_excluded_tool("mcp_policies")
    dashboard.choose_category(form, restricted)
    form.submit
    expect(dashboard).to have_eligible_tool("mcp_policies")
    expect(dashboard).to have_excluded_tool("mcp_manuals")
    expect(first.bindings.pluck(:local_name)).to eq(["mcp_help"])
    expect(second.bindings.pluck(:fixed_arguments)).to contain_exactly(
      { "collections" => ["manuals"], "include_archived" => false },
      { "collections" => ["policies"], "include_archived" => false },
    )
  end
end
