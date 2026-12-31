# frozen_string_literal: true

require_relative "../../plugin_helper"
require_relative "../../support/mcp_helpers"

RSpec.describe DiscourseChatbot::Mcp::Connection do
  include DiscourseChatbot::McpHelpers

  let(:endpoint) { "https://a.example.org/mcp" }
  let(:server) { DiscourseChatbot::Mcp::Server.new(endpoint: endpoint, timeout_seconds: 5) }

  implementations =
    DiscourseChatbot::Mcp::Connection::SDK ? %i[sdk compatibility] : [:compatibility]
  implementations.each do |implementation|
    context "with the #{implementation} transport" do
      subject(:client) { described_class.new(server, transport: implementation) }

      it "negotiates once, accepts SSE and uses sessionless calls" do
        calls = []
        serve_catalogue(
          endpoint,
          tools: [definition],
          calls: calls,
          stream: true,
        ) do |request, params|
          expect(params["arguments"]).to eq("query" => "how")
          rpc_reply(request, { content: [{ type: "text", text: "help" }] }, stream: true)
        end

        expect(client.catalogue).to eq([definition])
        expect(client.protocol_version).to eq("2026-07-28")
        expect(client.call("search", { "query" => "how" })["content"].first["text"]).to eq("help")
        client.close

        expect(calls.pluck("method")).to eq(%w[server/discover tools/list tools/call])
        expect(calls.last.dig("params", "_meta", "io.modelcontextprotocol/protocolVersion")).to eq(
          "2026-07-28",
        )
        expect(a_request(:delete, endpoint)).not_to have_been_made
      end

      it "initializes a classic session and reconnects once on expiration" do
        calls = []
        expired = true
        serve_catalogue(endpoint, tools: [definition], calls: calls, classic: true) do |request, _|
          expect(request.headers["Mcp-Session-Id"]).to eq("catalogue")
          if expired
            expired = false
            { status: 404 }
          else
            rpc_reply(request, { content: [] })
          end
        end
        expect(client.catalogue).to eq([definition])
        expect(client.call("search", { "query" => "how" })).to eq("content" => [])
        client.close
        expect(calls.pluck("method")).to eq(
          %w[
            server/discover
            initialize
            notifications/initialized
            tools/list
            tools/call
            server/discover
            initialize
            notifications/initialized
            tools/call
          ],
        )
        expect(
          a_request(:delete, endpoint).with(headers: { "Mcp-Session-Id" => "catalogue" }),
        ).to have_been_made.once
      end

      it "honours rate limits without retrying with a different lifecycle" do
        stub_request(:post, endpoint).to_return(status: 429, headers: { "Retry-After" => "90" })
        expect { client.catalogue }.to raise_error(
          DiscourseChatbot::Mcp::Error,
          "rate_limited",
        ) do |error|
          expect(error.retry_after).to eq(90)
        end
        expect(a_request(:post, endpoint)).to have_been_made.once
      end

      it "does not retry an ambiguous timeout or follow a redirect" do
        stub_request(:post, endpoint).to_timeout
        expect { client.catalogue }.to raise_error(DiscourseChatbot::Mcp::Error, "timeout")
        expect(a_request(:post, endpoint)).to have_been_made.once
        stub_request(:post, endpoint).to_return(
          status: 307,
          headers: {
            "Location" => "https://b.example.org",
          },
        )
        expect { client.catalogue }.to raise_error(DiscourseChatbot::Mcp::Error, "redirect")
        expect(a_request(:post, "https://b.example.org")).not_to have_been_made
      end

      it "stops reading when the decoded body is too large" do
        stub_request(:post, endpoint).to_return(
          status: 200,
          body: "x" * (SiteSetting.chatbot_mcp_response_bytes + 1),
        )
        expect { client.catalogue }.to raise_error(DiscourseChatbot::Mcp::Error, "too_large")
      end
    end
  end
end
