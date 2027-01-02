# frozen_string_literal: true

require "event_stream_parser"

module DiscourseChatbot
  module Mcp
    # Only for hosts whose locked json_schemer is too old for the SDK.
    class CompatibilityTransport
      MODERN = "2026-07-28"
      CLASSIC = %w[2025-11-25 2025-06-18 2025-03-26 2024-11-05].freeze

      attr_reader :protocol_version

      def initialize(endpoint, http)
        @client =
          Faraday.new(url: endpoint) do |builder|
            builder.request :json
            builder.headers["Accept"] = "application/json, text/event-stream"
            http.install(builder)
          end
      end

      def connect(client_info:, mode:)
        @info = client_info
        @protocol_version = MODERN
        discovery = handshake("server/discover", {})
        return if discovery&.dig("supportedVersions")&.include?(MODERN)
        @protocol_version = nil
        result =
          handshake(
            "initialize",
            protocolVersion: CLASSIC.first,
            clientInfo: @info,
            capabilities: {
            },
          )
        @protocol_version = result&.fetch("protocolVersion", nil)
        raise Error, :protocol if CLASSIC.exclude?(@protocol_version)
        send_request(request: { jsonrpc: "2.0", method: "notifications/initialized" })
      end

      def send_request(request:)
        method = request[:method]
        headers = session_headers.merge("Mcp-Method" => method)
        headers["Mcp-Name"] = request.dig(:params, :name) if method == "tools/call"
        if @protocol_version == MODERN
          request[:params][:_meta] = {
            "io.modelcontextprotocol/protocolVersion" => MODERN,
            "io.modelcontextprotocol/clientInfo" => @info,
            "io.modelcontextprotocol/clientCapabilities" => {
            },
          }
        end
        text = +""
        parser = EventStreamParser::Parser.new
        found =
          catch(:received) do
            response =
              @client.post("", request, headers) do |req|
                req.options.on_data =
                  proc do |chunk, _, env|
                    @session ||= env.response_headers["Mcp-Session-Id"] if method == "initialize"
                    if env.response_headers["content-type"].to_s.start_with?("text/event-stream")
                      parser.feed(chunk) do |_type, data|
                        packet = JSON.parse(data, max_nesting: 32)
                        throw :received, packet if packet["id"] == request[:id]
                      end
                    else
                      text << chunk
                    end
                  end
              end
            return if !request[:id] || !response.success?
            JSON.parse(text, max_nesting: 32)
          end
        found
      end

      def close
        return if @session.blank?
        @client.delete("", nil, session_headers) { |req| req.options.on_data = proc {} }
      end

      private

      def session_headers
        { "Mcp-Session-Id" => @session, "MCP-Protocol-Version" => @protocol_version }.compact
      end

      def handshake(method, params)
        id = SecureRandom.uuid
        response = send_request(request: { jsonrpc: "2.0", method: method, id: id, params: params })
        return unless response && response["jsonrpc"] == "2.0" && response["id"] == id
        response["result"]
      end
    end
  end
end
