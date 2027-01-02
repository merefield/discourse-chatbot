# frozen_string_literal: true

module DiscourseChatbot
  module McpHelpers
    def enable_mcp
      SiteSetting.chatbot_enabled = true
      SiteSetting.chatbot_mcp_enabled = true
    end

    def second_definition
      entry = definition(field: "term")
      entry["inputSchema"]["properties"].merge!(
        "collections" => {
          "type" => "array",
          "items" => {
            "type" => "string",
          },
        },
        "include_archived" => {
          "type" => "boolean",
        },
      )
      entry["inputSchema"]["required"] = %w[term collections include_archived]
      entry
    end

    def publish_server(name: "A", tools: [definition], **attributes)
      server =
        DiscourseChatbot::Mcp::Server.create!(
          name: name,
          endpoint: "https://#{name.downcase}.example.org/mcp",
          enabled: true,
          **attributes,
        )
      serve_catalogue(server.endpoint, tools: tools)
      refresh_server(server)
      server
    end

    def refresh_server(server)
      Jobs::ChatbotMcpRefresh.new.execute(server_id: server.id, generation: server.generation)
      server.reload
    end

    def bind_tool(tool, **attributes)
      binding =
        tool.bindings.build(
          local_name: "mcp_help",
          purpose: "Search the help centre",
          bands: DiscourseChatbot::TRUST_LEVELS,
          public_data: true,
          category_ids: [SiteSetting.uncategorized_category_id],
          exposed_inputs: ["query"],
          result_mapping: {
            "collection" => "matches",
            "text" => "excerpt",
            "url" => "href",
            "title" => "heading",
          },
          enabled: true,
          **attributes,
        )
      binding.approve!(tool.fingerprint)
      binding.save!
      binding
    end

    def definition(name = "search", field: "query")
      {
        "name" => name,
        "description" => "Locate public material",
        "inputSchema" => {
          "type" => "object",
          "properties" => {
            field => {
              "type" => "string",
            },
          },
          "required" => [field],
        },
        "annotations" => {
          "readOnlyHint" => true,
        },
      }
    end

    def rpc_reply(request, result, stream: false, headers: {})
      packet = { jsonrpc: "2.0", id: JSON.parse(request.body)["id"], result: result }
      if stream
        {
          headers: headers.merge("Content-Type" => "text/event-stream"),
          body: ": comment\r\n\r\nevent: message\r\ndata: #{packet.to_json}\r\n\r\n",
        }
      else
        { headers: headers.merge("Content-Type" => "application/json"), body: packet.to_json }
      end
    end

    def serve_catalogue(url, tools:, calls: [], classic: false, stream: false, &handler)
      stub_request(:delete, url).to_return(status: 204)
      stub_request(:post, url).to_return do |request|
        packet = JSON.parse(request.body)
        calls << packet
        case packet["method"]
        when "server/discover"
          if classic
            { status: 400 }
          else
            rpc_reply(request, { supportedVersions: ["2026-07-28"], capabilities: { tools: {} } })
          end
        when "initialize"
          rpc_reply(
            request,
            { protocolVersion: "2025-06-18", capabilities: { tools: {} } },
            headers: {
              "Mcp-Session-Id" => "catalogue",
            },
          )
        when "notifications/initialized"
          { status: 202 }
        when "tools/list"
          rpc_reply(request, { tools: tools }, stream: stream)
        when "tools/call"
          handler.call(request, packet.fetch("params"))
        else
          raise "Unexpected request"
        end
      end
    end
  end
end
