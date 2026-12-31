# frozen_string_literal: true

require_relative "../../plugin_helper"
require_relative "../../support/mcp_helpers"

RSpec.describe DiscourseChatbot::Mcp::Execution do
  include DiscourseChatbot::McpHelpers

  subject(:execution) { described_class.new }

  let(:server) { publish_server }
  let(:binding) { bind_tool(server.tools.first, max_calls: 6, result_mapping: {}) }
  let(:input) { { "query" => "How?" } }
  let(:calls) { [] }

  before do
    enable_mcp
    SiteSetting.chatbot_mcp_calls = 6
  end

  after { execution.close }

  it "can retain the first short result even when only the minimum evidence allowance is available" do
    SiteSetting.chatbot_mcp_evidence_tokens = 64
    serve_catalogue(server.endpoint, tools: []) do |request, _|
      rpc_reply(request, { content: [{ type: "text", text: "Eight" }] })
    end
    expect(execution.run(binding, input) { true }.content).to include("Eight")
    expect(execution.budget.evidence).to be <= 64
  end

  it "counts three unsuccessful read-only attempts, independently of another alias or input" do
    other = bind_tool(binding.tool, local_name: "guide")
    serve_catalogue(server.endpoint, tools: [], calls: calls) do |request, _|
      rpc_reply(
        request,
        { isError: true, content: [{ type: "text", text: "Private upstream detail" }] },
      )
    end
    3.times do
      expect { execution.run(binding, input) { true } }.to raise_error(
        DiscourseChatbot::Mcp::Error,
        "tool_error",
      )
    end
    expect { execution.run(binding, input) { true } }.to raise_error(
      DiscourseChatbot::Mcp::Error,
      "stopped",
    )
    expect { execution.run(binding, { "query" => "Different" }) { true } }.to raise_error(
      DiscourseChatbot::Mcp::Error,
      "tool_error",
    )
    expect { execution.run(other, input) { true } }.to raise_error(
      DiscourseChatbot::Mcp::Error,
      "tool_error",
    )
    expect(calls.pluck("method").tally).to eq("server/discover" => 1, "tools/call" => 5)
    expect(execution.calls.to_json).not_to include("Private upstream detail", "How?", "Different")
  end

  it "does not retry an ambiguous failure or reuse an exhausted global call budget" do
    SiteSetting.chatbot_mcp_calls = 1
    stub_request(:post, server.endpoint).to_timeout
    expect { execution.run(binding, input) { true } }.to raise_error(
      DiscourseChatbot::Mcp::Error,
      "timeout",
    )
    expect { execution.run(binding, input) { true } }.to raise_error(
      DiscourseChatbot::Mcp::Error,
      "stopped",
    )
    expect { execution.run(binding, { "query" => "Other" }) { true } }.to raise_error(
      DiscourseChatbot::Mcp::Error,
      "call_limit",
    )
    expect(a_request(:post, server.endpoint)).to have_been_made.times(3)
  end

  it "stops permanently on a malformed result and classifies an empty success separately" do
    serve_catalogue(server.endpoint, tools: [], calls: calls) do |request, params|
      result = params.dig("arguments", "query") == "How?" ? { content: false } : { content: [] }
      rpc_reply(request, result)
    end
    expect { execution.run(binding, input) { true } }.to raise_error(
      DiscourseChatbot::Mcp::Error,
      "invalid_result",
    )
    expect { execution.run(binding, input) { true } }.to raise_error(
      DiscourseChatbot::Mcp::Error,
      "stopped",
    )
    expect { execution.run(binding, { "query" => "Other" }) { true } }.to raise_error(
      DiscourseChatbot::Mcp::Error,
      "empty",
    )
    expect(calls.pluck("method")).to eq(%w[server/discover tools/call tools/call])
  end

  it "defers requests for the server when asked to back off" do
    serve_catalogue(server.endpoint, tools: [], calls: calls) do |_request, _|
      { status: 429, headers: { "Retry-After" => "75" } }
    end
    expect { execution.run(binding, input) { true } }.to raise_error(
      DiscourseChatbot::Mcp::Error,
      "rate_limited",
    )
    expect(server.reload.retry_at).to be_within(2.seconds).of(75.seconds.from_now)
    expect(server.blocked?).to be(true)
    expect(server.status).to eq("backoff")
    expect(server.enqueue_refresh).to eq(false)
    expect(calls.pluck("method")).to eq(%w[server/discover tools/call])
    freeze_time 76.seconds.from_now
    expect(server.status).to eq("ready")
    expect(server.blocked?).to eq(false)
  end
end
