# frozen_string_literal: true

require_relative "../plugin_helper"
require_relative "../support/mcp_helpers"

RSpec.describe "Chatbot MCP administration" do
  include DiscourseChatbot::McpHelpers

  fab!(:admin)
  fab!(:member, :user)
  fab!(:area, :category)
  fab!(:support, :group)

  let(:root) { "/chatbot/admin/mcp" }
  let(:server) { publish_server(tools: [definition, definition("fetch")]) }
  let(:tool) { server.tools.find_by!(remote_name: "search") }
  let(:binding_params) do
    {
      binding: {
        tool_id: tool.id,
        local_name: "mcp_help",
        purpose: "Find a guide",
        enabled: true,
        public_data: true,
        bands: %w[low medium high],
        category_ids: [area.id],
        exposed_inputs: ["query"],
      },
      reviewed: true,
      fingerprint: tool.fingerprint,
    }
  end

  before { enable_mcp }

  describe "#index" do
    it "denies anonymous and non-admin access to every management and test operation" do
      get "#{root}/servers.json"
      expect(response.status).to be_in([403, 404])
      sign_in(member)
      {
        get: %w[servers servers/1 tests/abc],
        post: %w[
          servers
          servers/1/approve
          servers/1/refresh
          bindings
          bindings/preview
          bindings/1/test
          effective
          policies
        ],
        put: %w[servers/1 bindings/1 policies/1],
        delete: %w[servers/1 bindings/1 policies/1],
      }.each do |method, paths|
        paths.each do |path|
          public_send(method, "#{root}/#{path}.json")
          expect(response.status).to be_in([403, 404])
        end
      end
    end
  end

  describe "#create" do
    before { sign_in(admin) }

    it "stores a write-only secret, replaces it and clears it without returning it" do
      secret = SecureRandom.hex
      endpoint = "https://a.example.org/lookup"
      post "#{root}/servers.json",
           params: {
             server: {
               name: "A",
               endpoint: endpoint,
               auth_mode: "header",
               secret: secret,
             },
           },
           as: :json
      expect(response.status).to eq(201)
      id = response.parsed_body["id"]
      path = "#{root}/servers/#{id}.json"
      replacement = SecureRandom.hex
      put path, params: { server: { secret: replacement } }, as: :json
      expect(response.status).to eq(200)
      get "#{root}/servers.json"
      expect(response.body).not_to include(secret, replacement, "secret_ciphertext")
      expect(response.parsed_body["servers"].first["has_secret"]).to eq(true)
      get path
      expect(response.body).not_to include(secret, replacement, "secret_ciphertext")
      put path, params: { server: { secret: "", auth_mode: "none" } }, as: :json
      expect(response.status).to eq(200)
      expect(DiscourseChatbot::Mcp::Server.find(id).secret_ciphertext).to be_nil
      expect(a_request(:any, endpoint)).not_to have_been_made
      delete path
      expect(response.status).to eq(204)
    end

    it "rejects unreviewed, destructive and colliding bindings and duplicate policy destinations" do
      post "#{root}/bindings.json", params: binding_params.except(:reviewed), as: :json
      expect(response.status).to eq(422)
      post "#{root}/bindings.json", params: binding_params, as: :json
      expect(response.status).to eq(201)
      id = response.parsed_body["id"]
      %w[Calculate MCP_HELP].each do |name|
        binding_params[:binding][:local_name] = name
        post "#{root}/bindings.json", params: binding_params, as: :json
        expect(response.status).to eq(422)
      end
      policy = { policy: { category_id: area.id, binding_id: id, mode: "required" } }
      post "#{root}/policies.json", params: policy, as: :json
      expect(response.status).to eq(201)
      post "#{root}/policies.json", params: policy, as: :json
      expect(response.status).to eq(422)
      tool.update!(annotations: { "destructiveHint" => true })
      expect(tool.reviewable?).to eq(false)
    end
  end

  describe "#preview" do
    before { sign_in(admin) }

    it "returns the projected definition without granting access or disclosing fixed input" do
      second = publish_server(name: "B", tools: [second_definition])
      options = binding_params
      options[:binding].merge!(
        tool_id: second.tools.first.id,
        exposed_inputs: ["term"],
        fixed_arguments: {
          collections: ["manuals"],
          include_archived: false,
        },
      )
      post "#{root}/bindings/preview.json", params: options, as: :json
      expect(response.status).to eq(200)
      expect(response.parsed_body["tokens"]).to be_positive
      expect(response.parsed_body.dig("definition", "parameters", "required")).to eq(["term"])
      expect(response.body).not_to include("manuals", "include_archived")
      expect(second.bindings).to be_empty
      options[:fingerprint] = second.tools.first.fingerprint
      post "#{root}/bindings.json", params: options, as: :json
      expect(response.status).to eq(201)
      expect(second.bindings.first.fixed_arguments).to include("include_archived" => false)
    end
  end

  describe "#approve" do
    before { sign_in(admin) }

    it "pins only explicitly chosen tools and keeps the new bindings disabled" do
      selected = server.tools.map { |item| { id: item.id, fingerprint: item.fingerprint } }
      post "#{root}/servers/#{server.id}/approve.json",
           params: {
             selection: selected,
             reviewed: true,
           },
           as: :json
      expect(response.status).to eq(204)
      serve_catalogue(server.endpoint, tools: [definition, definition("fetch"), definition("new")])
      refresh_server(server)
      expect(server.bindings.pluck(:enabled)).to eq([false, false])
      get "#{root}/servers/#{server.id}.json"
      expect(response.parsed_body["tools"].size).to eq(3)
      expect(response.parsed_body["server"]).to include("discovered" => 3, "approved" => 2)
    end
  end

  describe "#effective" do
    before { sign_in(admin) }

    it "excludes a staff binding in public and allows it only for the restricted audience" do
      support.add(admin)
      SiteSetting.chatbot_high_trust_groups = support.id.to_s
      restricted = Fabricate(:private_category, group: support)
      binding =
        bind_tool(
          tool,
          category_ids: [area.id, restricted.id],
          group_ids: [support.id],
          public_data: false,
        )
      params = { user_id: admin.id, kind: "topic", category_id: area.id }
      post "#{root}/effective.json", params: params, as: :json
      expect(response.parsed_body["excluded"]).to eq(binding.local_name => "audience")
      post "#{root}/effective.json", params: params.merge(category_id: restricted.id), as: :json
      expect(response.parsed_body["selected"]).to eq([binding.local_name])
    end
  end

  describe "#test" do
    before { sign_in(admin) }

    it "executes a reviewed sample only in the worker and returns a bounded diagnostic" do
      binding = bind_tool(tool, result_mapping: {})
      sample = "public test sample"
      serve_catalogue(server.endpoint, tools: []) do |request, _|
        rpc_reply(request, { content: [{ type: "text", text: "long guide " * 600 }] })
      end
      post "#{root}/bindings/#{binding.id}/test.json",
           params: {
             sample_input: {
               query: sample,
             },
           },
           as: :json
      expect(response.status).to eq(202)
      id = response.parsed_body["id"]
      expect(Jobs::ChatbotMcpTest.jobs.to_json).not_to include(sample)
      Jobs::ChatbotMcpTest.new.execute(admin_id: admin.id, test_id: id)
      get "#{root}/tests/#{id}.json"
      expect(response.parsed_body).to include("status" => "complete", "truncated" => true)
      expect(response.parsed_body["excerpt"].length).to be <= 1200
      delete "#{root}/bindings/#{binding.id}.json"
      expect(response.status).to eq(204)
      expect(tool.bindings.reload).to be_empty
    end
  end
end
