# frozen_string_literal: true

require_relative "../../plugin_helper"
require_relative "../../support/mcp_helpers"

RSpec.describe Jobs::ChatbotMcpRefresh do
  include DiscourseChatbot::McpHelpers

  before { enable_mcp }

  it "deduplicates queued refreshes and ignores a redelivered job" do
    server = publish_server
    expect(server.enqueue_refresh).to eq(true)
    args = { server_id: server.id, generation: server.generation, token: server.refresh_token }
    expect(server.enqueue_refresh).to eq(false)
    expect { described_class.new.execute(args) }.to change { server.reload.revision }.by(1)
    expect { described_class.new.execute(args) }.not_to change { server.reload.revision }
  end

  it "publishes all pages in a worker, never auto-approves additions, and rejects a repeating cursor" do
    server = publish_server
    expect(server.protocol_version).to eq("2026-07-28")
    expect(server.bindings).to be_empty
    first = server.tools.first
    approved = bind_tool(first)
    repeating = false
    stub_request(:post, server.endpoint).to_return do |request|
      packet = JSON.parse(request.body)
      if packet["method"] == "server/discover"
        rpc_reply(request, { supportedVersions: ["2026-07-28"] })
      elsif packet.dig("params", "cursor").nil? || repeating
        rpc_reply(request, { tools: [definition("fetch")], nextCursor: "more" })
      else
        rpc_reply(request, { tools: [definition] })
      end
    end
    refresh_server(server)
    expect(server.tools.pluck(:remote_name)).to contain_exactly("search", "fetch")
    expect(server.bindings.pluck(:id)).to eq([approved.id])
    expect(approved.reload.approved?).to eq(true)
    repeating = true
    expect { refresh_server(server) }.not_to change(server, :revision)
    expect(server.status).to eq("stale")
    expect(server.last_error).to eq("invalid_cursor")
    expect(server.tools.pluck(:remote_name)).to contain_exactly("search", "fetch")
    freeze_time 25.hours.from_now
    expect(server.expired?).to eq(true)
  end

  it "suspends a changed or removed tool and invalidates an old endpoint generation" do
    server = publish_server
    binding = bind_tool(server.tools.first)
    serve_catalogue(server.endpoint, tools: [second_definition])
    refresh_server(server)
    expect(binding.reload.approved?).to eq(false)
    serve_catalogue(server.endpoint, tools: [definition])
    refresh_server(server)
    expect(binding.reload.approved?).to eq(false)
    serve_catalogue(server.endpoint, tools: [])
    refresh_server(server)
    expect(binding.tool.reload.available).to eq(false)
    serve_catalogue(server.endpoint, tools: [definition])
    refresh_server(server)
    expect(binding.reload.approved?).to eq(false)

    server.update!(endpoint: "https://changed.example.org/other")
    described_class.new.execute(server_id: server.id, generation: server.generation - 1)
    expect(a_request(:post, server.endpoint)).not_to have_been_made
    expect(server.reload.synced_at).to be_nil
  end

  it "discards late results when a connection is disabled and skips all requests when off" do
    server = publish_server
    stub_request(:post, server.endpoint).to_return do |request|
      if JSON.parse(request.body)["method"] == "server/discover"
        rpc_reply(request, { supportedVersions: ["2026-07-28"] })
      else
        server.update!(enabled: false)
        rpc_reply(request, { tools: [definition("unexpected")] })
      end
    end
    refresh_server(server)
    expect(server.tools.pluck(:remote_name)).to eq(["search"])
    server.update!(enabled: true)
    SiteSetting.chatbot_mcp_enabled = false
    expect { refresh_server(server) }.not_to change(server, :revision)
    expect(server.enabled).to eq(true)
  end

  it "enforces dedicated authentication and never retries a rejected credential" do
    secret = SecureRandom.hex
    server = publish_server(auth_mode: "header", secret: secret)
    expect(server.secret_ciphertext).not_to include(secret)
    expect(
      a_request(:post, server.endpoint).with(headers: { "Authorization" => "Bearer #{secret}" }),
    ).to have_been_made.twice
    replacement = SecureRandom.hex
    server.update!(header_name: "X-Access-Key", scheme: "", secret: replacement)
    stub_request(:post, server.endpoint).to_return(status: 401, body: replacement)
    refresh_server(server)
    expect(
      a_request(:post, server.endpoint).with(headers: { "X-Access-Key" => replacement }),
    ).to have_been_made.once
    expect(server.last_error).to eq("unauthorized")
    server.update!(enabled: false, secret: "")
    expect(server.secret_ciphertext).to be_nil
  end

  it "keeps a complete snapshot on malformed metadata, incomplete pagination and byte or count limits" do
    server = publish_server
    approved = bind_tool(server.tools.first)
    [
      [definition("changed"), definition.merge("annotations" => { "readOnlyHint" => "true" })],
      [
        definition("changed"),
        definition.merge("inputSchema" => { "type" => "object", "properties" => [] }),
      ],
      [definition("changed"), definition.merge("outputSchema" => "invalid")],
      [definition("changed"), definition.merge("description" => "Invalid\u0000description")],
      [definition("changed"), definition.merge("annotations" => { "title" => "Bad\u0000title" })],
      [definition("changed"), definition("changed")],
    ].each do |bad_page|
      serve_catalogue(server.endpoint, tools: bad_page)
      expect { refresh_server(server) }.not_to change(server, :revision)
      expect(server.last_error).to be_in(%w[invalid_catalogue duplicate_tool])
      expect(server.tools.pluck(:remote_name)).to eq(["search"])
      expect(approved.reload.approved?).to eq(true)
    end

    SiteSetting.chatbot_mcp_pages = 1
    stub_request(:post, server.endpoint).to_return do |request|
      if JSON.parse(request.body)["method"] == "server/discover"
        rpc_reply(request, { supportedVersions: ["2026-07-28"] })
      else
        rpc_reply(request, { tools: [definition("changed")], nextCursor: "next" })
      end
    end
    expect { refresh_server(server) }.not_to change(server, :revision)
    expect(server.last_error).to eq("page_limit")
    SiteSetting.chatbot_mcp_catalogue_tools = 1
    serve_catalogue(server.endpoint, tools: [definition, definition("changed")])
    expect { refresh_server(server) }.not_to change(server, :revision)
    expect(server.last_error).to eq("tool_limit")
    SiteSetting.chatbot_mcp_catalogue_bytes = 1024
    serve_catalogue(server.endpoint, tools: [definition.merge("description" => "abc" * 330)])
    expect { refresh_server(server) }.not_to change(server, :revision)
    expect(server.last_error).to eq("too_large")
    expect(approved.reload.approved?).to eq(true)
  end

  it "keeps names stable across reorder and name changes and revokes access on a credential change" do
    server = publish_server(tools: [definition, definition("lookup")])
    binding = bind_tool(server.tools.find_by!(remote_name: "search"))
    original = binding.tool_id
    server.update!(name: "Renamed")
    serve_catalogue(server.endpoint, tools: [definition("lookup"), definition])
    refresh_server(server)
    expect(binding.reload.approved?).to eq(true)
    expect(binding.local_name).to eq("mcp_help")
    expect(binding.tool_id).to eq(original)
    secret = SecureRandom.hex
    server.update!(auth_mode: "header", secret: secret)
    expect(binding.reload.approved?).to eq(false)
    expect(binding.tool.available).to eq(false)
    serve_catalogue(server.endpoint, tools: [definition.merge("description" => secret)])
    refresh_server(server)
    expect(server.last_error).to eq("invalid_response")
    expect(server.tools.pluck(:description)).not_to include(secret)
    expect(server.inspect).not_to include(secret, server.secret_ciphertext)
  end

  it "keeps catalogue cache keys and encrypted credentials separate across databases" do
    secret = SecureRandom.hex
    server = publish_server(auth_mode: "header", secret: secret)
    catalogue = DiscourseChatbot::Mcp::Configuration
    expect(catalogue.catalogue(server).pluck("remote_name")).to eq(["search"])
    server.tools.first.update!(remote_name: "another")
    RailsMultisite::ConnectionManagement.stubs(:current_db).returns("another-site")
    expect(catalogue.catalogue(server).pluck("remote_name")).to eq(["another"])
    expect { server.auth_headers }.to raise_error(DiscourseChatbot::Mcp::Error, "invalid_secret")
  end

  it "discards a late catalogue after the server is deleted" do
    server = publish_server
    id = server.id
    stub_request(:post, server.endpoint).to_return do |request|
      if JSON.parse(request.body)["method"] == "server/discover"
        rpc_reply(request, { supportedVersions: ["2026-07-28"] })
      else
        server.destroy!
        rpc_reply(request, { tools: [definition("late")] })
      end
    end
    described_class.new.execute(server_id: id, generation: server.generation)
    expect(DiscourseChatbot::Mcp::Tool.where(server_id: id)).to be_empty
  end
end
