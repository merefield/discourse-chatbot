# frozen_string_literal: true

require_relative "../../plugin_helper"
require_relative "../../support/mcp_helpers"

RSpec.describe DiscourseChatbot::Mcp::Connection do
  include DiscourseChatbot::McpHelpers

  let(:endpoint) { "https://a.example.org/mcp" }
  let(:server) { DiscourseChatbot::Mcp::Server.new(endpoint: endpoint, timeout_seconds: 5) }

  if described_class::SDK
    it "loads the pinned SDK even when another load path contains mcp/client" do
      serve_catalogue(endpoint, tools: [definition])
      Dir.mktmpdir do |path|
        FileUtils.mkdir_p(File.join(path, "mcp"))
        FileUtils.touch(File.join(path, "mcp/client.rb"))
        $LOAD_PATH.unshift(path)
        begin
          expect(described_class.new(server).catalogue).to eq([definition])
          origin = ::MCP::Client::HTTP.instance_method(:connect).source_location.first
          expect(File.realpath(origin)).to start_with(
            File.realpath(Gem.loaded_specs.fetch("mcp").full_gem_path),
          )
        ensure
          $LOAD_PATH.delete(path)
        end
      end
    end
  end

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

      it "closes a partially initialized session and negotiates afresh after a failed notification" do
        calls = []
        serve_catalogue(endpoint, tools: [definition], calls: calls, classic: true)
        stub_request(:post, endpoint)
          .with { |request| JSON.parse(request.body)["method"] == "notifications/initialized" }
          .to_return(status: 503, headers: { "Retry-After" => "17" })
        stub_request(:delete, endpoint).to_return(status: 500)

        expect { client.catalogue }.to raise_error(
          DiscourseChatbot::Mcp::Error,
          "unavailable",
        ) do |error|
          expect(error.retry_after).to eq(17)
        end
        serve_catalogue(endpoint, tools: [definition], calls: calls)
        stub_request(:delete, endpoint).to_return(status: 500)
        expect(client.catalogue).to eq([definition])
        client.close
        expect(
          a_request(:delete, endpoint).with(headers: { "Mcp-Session-Id" => "catalogue" }),
        ).to have_been_made.once
        expect(calls.pluck("method")).to eq(
          %w[server/discover initialize server/discover tools/list],
        )
        expect(a_request(:delete, endpoint)).to have_been_made.once
      end

      it "keeps an interrupted handshake available for bounded teardown only" do
        serve_catalogue(endpoint, tools: [definition], classic: true)
        stub_request(:post, endpoint)
          .with { |request| JSON.parse(request.body)["method"] == "notifications/initialized" }
          .to_return { throw :interrupted }

        catch(:interrupted) do
          client.catalogue
        ensure
          client.close
        end
        expect(
          a_request(:delete, endpoint).with(headers: { "Mcp-Session-Id" => "catalogue" }),
        ).to have_been_made.once
      end

      it "does not replay a failed handshake as an expired tool call" do
        calls = []
        serve_catalogue(endpoint, tools: [definition], calls: calls, classic: true)
        stub_request(:post, endpoint)
          .with { |request| JSON.parse(request.body)["method"] == "notifications/initialized" }
          .to_return(status: 404)

        expect { client.call("search", { "query" => "how" }) }.to raise_error(
          DiscourseChatbot::Mcp::Error,
          "session_expired",
        )
        client.close
        expect(calls.pluck("method")).to eq(%w[server/discover initialize])
        expect(a_request(:delete, endpoint)).to have_been_made.once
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

      it "parses multiple SSE frames across arbitrary network chunk boundaries" do
        split_chunks =
          Module.new do
            def perform(env, &operation)
              callback = env.request.on_data
              env.request.on_data =
                proc do |data, size, response|
                  data
                    .bytes
                    .each_slice(7) { |bytes| callback.call(bytes.pack("C*"), size, response) }
                end
              super(env, &operation)
            end
          end
        client.http.extend(split_chunks)
        serve_catalogue(endpoint, tools: [definition], stream: true) do |request, _|
          packet =
            rpc_reply(request, { content: [{ type: "text", text: "A blue guide" }] }, stream: true)
          packet[:body].prepend(
            "event: message\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/message\"}\n\n",
          )
          packet
        end
        expect(client.catalogue).to eq([definition])
        expect(client.call("search", { "query" => "blue" }).dig("content", 0, "text")).to eq(
          "A blue guide",
        )
      end

      it "uses a single absolute deadline and refuses an already exhausted budget" do
        expect { client.call("search", { "query" => "blue" }, seconds: 0) }.to raise_error(
          DiscourseChatbot::Mcp::Error,
          "timeout",
        )
        expect(a_request(:any, endpoint)).not_to have_been_made
      end

      it "uses the platform address checks before connecting" do
        FinalDestination::TestHelper.stub_to_fail do
          expect { client.catalogue }.to raise_error(DiscourseChatbot::Mcp::Error)
        end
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
