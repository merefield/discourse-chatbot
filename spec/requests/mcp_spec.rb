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
  let(:binding_params) { default_params_for(tool) }

  def default_params_for(remote)
    {
      binding: {
        tool_id: remote.id,
        local_name: "mcp_help",
        purpose: "Find a guide",
        enabled: true,
        public_data: true,
        bands: %w[low medium high],
        category_ids: [area.id],
        exposed_inputs: ["query"],
      },
      reviewed: true,
      fingerprint: remote.fingerprint,
    }
  end

  before { enable_mcp }

  describe "#index" do
    it "summarizes each server without querying each catalogue separately" do
      sign_in(admin)
      bind_tool(tool)
      other = publish_server(name: "B")
      bind_tool(other.tools.first, local_name: "mcp_manuals")
      bind_tool(other.tools.first, local_name: "mcp_returns")
      publish_server(name: "C", tools: [])

      queries = track_sql_queries { get "#{root}/servers.json" }
      expect(response.status).to eq(200)
      entries = response.parsed_body["servers"]
      expect(entries.pluck("name", "discovered", "approved")).to eq(
        [["A", 2, 1], ["B", 1, 1], ["C", 0, 0]],
      )
      expect(entries[1]["bindings"].pluck("local_name")).to contain_exactly(
        "mcp_manuals",
        "mcp_returns",
      )
      expect(queries.grep(/FROM "chatbot_mcp_(?:bindings|tools)"/i).size).to be <= 3
    end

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

  describe "#update" do
    before { sign_in(admin) }

    it "requires explicit confirmation of lost fixed inputs before reapproving a changed tool" do
      remote = publish_server(name: "B", tools: [second_definition])
      binding =
        bind_tool(
          remote.tools.first,
          exposed_inputs: ["term"],
          fixed_arguments: {
            "collections" => ["manuals"],
            "include_archived" => false,
          },
        )
      changed = second_definition
      changed["inputSchema"]["properties"].delete("collections")
      changed["inputSchema"]["required"].delete("collections")
      serve_catalogue(remote.endpoint, tools: [changed])
      refresh_server(remote)
      expect(binding.reload).not_to be_approved
      path = "#{root}/bindings/#{binding.id}.json"
      options = {
        id: binding.id,
        binding: {
          fixed_arguments: {
            include_archived: false,
          },
        },
        reviewed: true,
        fingerprint: binding.tool.fingerprint,
      }

      post "#{root}/bindings/preview.json", params: options, as: :json
      expect(response.status).to eq(422)
      expect(response.body).not_to include("manuals")
      put path, params: options.merge(discarded_fixed_inputs: ["include_archived"]), as: :json
      expect(response.status).to eq(422)
      expect(binding.reload).not_to be_approved
      expect(binding.fixed_arguments).to include("collections" => ["manuals"])

      options[:discarded_fixed_inputs] = ["collections"]
      post "#{root}/bindings/preview.json", params: options, as: :json
      expect(response.status).to eq(200)
      expect(binding.reload).not_to be_approved
      put path, params: options, as: :json
      expect(response.status).to eq(200)
      expect(binding.reload).to be_approved
      expect(binding.fixed_arguments).to eq("include_archived" => false)
    end

    it "keeps the citation mapping required by an existing strict policy" do
      binding = bind_tool(tool)
      post "#{root}/policies.json",
           params: {
             policy: {
               category_id: 0,
               binding_id: binding.id,
               mode: "strict",
             },
           },
           as: :json
      expect(response.status).to eq(201)
      path = "#{root}/bindings/#{binding.id}.json"
      options = { id: binding.id, binding: { result_mapping: { text: "excerpt" } } }
      post "#{root}/bindings/preview.json", params: options, as: :json
      expect(response.status).to eq(422)
      put path, params: options, as: :json
      expect(response.status).to eq(422)
      expect(binding.reload.result_mapping["url"]).to eq("href")

      options[:binding][:result_mapping][:url] = "source.link"
      put path, params: options, as: :json
      expect(response.status).to eq(200)
      expect(binding.reload.result_mapping["url"]).to eq("source.link")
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
      calls = []
      serve_catalogue(server.endpoint, tools: [], calls: calls) do |request, _|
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
      2.times { Jobs::ChatbotMcpTest.new.execute(admin_id: admin.id, test_id: id) }
      expect(calls.pluck("method")).to eq(%w[server/discover tools/call])
      get "#{root}/tests/#{id}.json"
      expect(response.parsed_body).to include("status" => "complete", "truncated" => true)
      expect(response.parsed_body["excerpt"].length).to be <= 1200
      delete "#{root}/bindings/#{binding.id}.json"
      expect(response.status).to eq(204)
      expect(tool.bindings.reload).to be_empty
    end

    it "skips a duplicate delivery if the request was already claimed after the cache read" do
      binding = bind_tool(tool, result_mapping: {})
      post "#{root}/bindings/#{binding.id}/test.json",
           params: {
             sample_input: {
               query: "public test sample",
             },
           },
           as: :json
      id = response.parsed_body.fetch("id")
      calls = []
      serve_catalogue(server.endpoint, tools: [], calls: calls) do |request, _|
        rpc_reply(request, { content: [{ type: "text", text: "guide" }] })
      end
      Discourse.cache.stubs(:delete).with(regexp_matches(/:request\z/)).returns(0)

      Jobs::ChatbotMcpTest.new.execute(admin_id: admin.id, test_id: id)
      expect(calls).to be_empty
      get "#{root}/tests/#{id}.json"
      expect(response.parsed_body["status"]).to eq("pending")
    end
  end

  describe "the two-server configuration" do
    before { sign_in(admin) }

    def approve_binding(remote, name, **fields)
      options = default_params_for(remote)
      options[:binding].merge!(tool_id: remote.id, local_name: name, **fields)
      post "#{root}/bindings.json", params: options, as: :json
      expect(response.status).to eq(201)
      response.parsed_body.fetch("id")
    end

    def preview(category, **who)
      post "#{root}/effective.json",
           params: {
             kind: "topic",
             category_id: category.id,
             **who,
           },
           as: :json
      expect(response.status).to eq(200)
      response.parsed_body
    end

    it "keeps two aliases and their document filters independent of server names and roles" do
      SiteSetting.chatbot_high_trust_groups = support.id.to_s
      support.add(admin)
      other =
        publish_server(
          name: "B",
          endpoint: "https://b.example.org/tools/mcp/",
          tools: [second_definition],
        )
      product = Fabricate(:category)
      restricted = Fabricate(:private_category, group: support)
      approve_binding(
        tool,
        "mcp_help",
        result_mapping: {
          collection: "matches",
          text: "excerpt",
          title: "heading",
          url: "href",
        },
      )
      shared = {
        exposed_inputs: ["term"],
        result_mapping: {
          collection: "data.items",
          title: "label",
          text: "passage",
          url: "source.link",
        },
      }
      target =
        approve_binding(
          other.tools.first,
          "mcp_manuals",
          **shared,
          category_ids: [product.id],
          purpose: "Search product manuals",
          fixed_arguments: {
            collections: ["manuals"],
            include_archived: false,
          },
        )
      staff =
        approve_binding(
          other.tools.first,
          "mcp_policies",
          **shared,
          category_ids: [product.id, restricted.id],
          public_data: false,
          group_ids: [support.id],
          purpose: "Search warranty policies",
          fixed_arguments: {
            collections: ["policies"],
            include_archived: false,
          },
        )
      post "#{root}/policies.json",
           params: {
             policy: {
               category_id: product.id,
               binding_id: target,
               mode: "strict",
             },
           },
           as: :json
      expect(response.status).to eq(201)
      policy = response.parsed_body.fetch("id")
      expect(preview(area, band: "low")["selected"]).to eq(["mcp_help"])
      expect(preview(product, band: "medium")).to include(
        "selected" => ["mcp_manuals"],
        "required" => "mcp_manuals",
        "missing_requirement" => false,
      )
      public_preview = preview(product, username: admin.username)
      expect(public_preview["selected"]).to eq(["mcp_manuals"])
      expect(public_preview.dig("excluded", "mcp_policies")).to eq("audience")
      expect(preview(restricted, username: admin.username)["selected"]).to eq(["mcp_policies"])
      put "#{root}/servers/#{other.id}.json",
          params: {
            server: {
              name: "Documentation",
            },
          },
          as: :json
      expect(response.status).to eq(200)
      get "#{root}/servers/#{other.id}.json"
      entries = response.parsed_body.dig("server", "bindings").index_by { |item| item["id"] }
      expect(entries.dig(staff, "fixed_arguments")).to eq(
        "collections" => ["policies"],
        "include_archived" => false,
      )
      expect(entries.dig(target, "fixed_arguments", "collections")).to eq(["manuals"])
      put "#{root}/bindings/#{target}.json", params: { binding: { enabled: false } }, as: :json
      expect(preview(product, band: "high")["missing_requirement"]).to be(true)
      delete "#{root}/policies/#{policy}.json"
      expect(response.status).to eq(204)
      delete "#{root}/servers/#{other.id}.json"
      expect(response.status).to eq(204)
      expect(DiscourseChatbot::Mcp::Binding.exists?(id: [staff, target])).to be(false)
      expect(preview(area, band: "low")["selected"]).to eq(["mcp_help"])
      expect(a_request(:post, server.endpoint)).to have_been_made.twice
      expect(a_request(:post, other.endpoint)).to have_been_made.twice
    end

    it "reconfigures the schema, endpoint, mapping and input entirely through the admin API" do
      path = "#{root}/servers/#{server.id}.json"
      endpoint = "https://archive.example.org/v2/read"
      changed = definition("find_records", field: "phrase")
      numeric = definition("lookup_count", field: "index")
      numeric["inputSchema"]["properties"]["index"] = { "type" => "integer" }
      serve_catalogue(endpoint, tools: [changed, numeric]) do |request, params|
        case params.fetch("name")
        when "find_records"
          expect(params.fetch("arguments")).to eq("phrase" => "history")
          rpc_reply(
            request,
            {
              structuredContent: {
                entries: [
                  {
                    caption: "History",
                    detail: "Short history",
                    link: "https://archive.example.org/history",
                  },
                ],
              },
            },
          )
        when "lookup_count"
          expect(params.fetch("arguments")).to eq("index" => 10)
          rpc_reply(request, { content: [{ type: "text", text: "Ten items" }] })
        else
          raise "Unexpected remote tool"
        end
      end
      put path, params: { server: { endpoint: endpoint } }, as: :json
      expect(response.status).to eq(200)
      server.reload
      Jobs::ChatbotMcpRefresh.new.execute(
        server_id: server.id,
        generation: server.generation,
        token: server.refresh_token,
      )
      get path
      expect(response.parsed_body["tools"].pluck("remote_name")).to contain_exactly(
        "find_records",
        "lookup_count",
      )
      records =
        approve_binding(
          server.tools.find_by!(remote_name: "find_records"),
          "read_archive",
          exposed_inputs: ["phrase"],
          result_mapping: {
            collection: "entries",
            title: "caption",
            text: "detail",
            url: "link",
          },
        )
      number =
        approve_binding(
          server.tools.find_by!(remote_name: "lookup_count"),
          "item_count",
          exposed_inputs: ["index"],
        )
      [
        [records, { phrase: "history" }, "Short history"],
        [number, { index: 10 }, "Ten items"],
      ].each do |id, input, text|
        post "#{root}/bindings/#{id}/test.json", params: { sample_input: input }, as: :json
        expect(response.status).to eq(202)
        test_id = response.parsed_body.fetch("id")
        Jobs::ChatbotMcpTest.new.execute(admin_id: admin.id, test_id: test_id)
        get "#{root}/tests/#{test_id}.json"
        expect(response.parsed_body.fetch("excerpt")).to include(text)
      end
      post "#{root}/bindings/#{number}/test.json",
           params: {
             sample_input: {
               index: "10",
             },
           },
           as: :json
      expect(response.status).to eq(422)
      expect(a_request(:post, endpoint)).to have_been_made.times(6)
    end

    it "previews the real local first-tool requirement and never calls a decision endpoint" do
      SiteSetting.chatbot_tools_low_trust = "calculate"
      SiteSetting.chatbot_decision_provider = "openai_decisions"
      SiteSetting.chatbot_openai_decisions_key = SecureRandom.hex
      SiteSetting.chatbot_system_one_tool_selection_enabled = true
      post "#{root}/policies.json",
           params: {
             policy: {
               category_id: area.id,
               local_name: "calculate",
               mode: "required",
             },
           },
           as: :json
      expect(response.status).to eq(201)
      expect(preview(area, band: "low")).to include(
        "local" => ["calculate"],
        "required" => "calculate",
        "missing_requirement" => false,
        "selector" => true,
      )
      SiteSetting.chatbot_tools_low_trust = ""
      expect(preview(area, band: "low")["missing_requirement"]).to be(true)
      expect(WebMock).not_to have_requested(:post, "https://api.openai.com/v1/decisions")
    end
  end
end
