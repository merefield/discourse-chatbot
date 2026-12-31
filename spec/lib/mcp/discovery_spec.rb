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
end
