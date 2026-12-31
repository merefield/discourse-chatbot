# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class Connection
      INFO = { name: "discourse-chatbot", version: "1" }.freeze
      SDK = Gem.loaded_specs.key?("mcp")

      attr_reader :protocol_version, :http

      def initialize(server, transport: SDK ? :sdk : :compatibility)
        @server = server
        @implementation = transport
        @http = BoundedHttp.new(server.endpoint, server.auth_headers)
      end

      def catalogue
        result = []
        cursors = Set.new
        cursor = nil
        pages = SiteSetting.chatbot_mcp_pages
        limit(
          seconds: @server.timeout_seconds,
          total_bytes: SiteSetting.chatbot_mcp_catalogue_bytes,
          requests: pages + 3,
        ) do
          connect
          loop do
            page = rpc("tools/list", cursor ? { cursor: cursor } : {})
            tools = page["tools"]
            raise Error, :invalid_catalogue unless tools.is_a?(Array)
            result.concat(tools)
            raise Error, :tool_limit if result.size > SiteSetting.chatbot_mcp_catalogue_tools
            cursor = page["nextCursor"]
            break if cursor.nil?
            unless cursor.is_a?(String) && cursor.present? && cursor.bytesize <= 4096 &&
                     cursors.add?(cursor)
              raise Error, :invalid_cursor
            end
            raise Error, :page_limit if cursors.length >= pages
          end
        end
        result
      end

      def call(name, arguments, seconds: @server.timeout_seconds, &authorize)
        limit(seconds: seconds, requests: 8) do
          begin
            connect
            authorize&.call
            result = rpc("tools/call", name: name, arguments: arguments)
            raise Error, :tool_error if result["isError"] == true
            if ![nil, false].include?(result["isError"]) ||
                 (!result["content"].is_a?(Array) && !result["structuredContent"].is_a?(Hash))
              raise Error, :invalid_result
            end
            result
          rescue BoundedHttp::Error => error
            raise unless error.code == "session_expired" && !@reconnected
            @reconnected = true
            @transport = nil
            retry
          end
        end
      end

      def close(seconds: 1)
        limit(seconds: seconds, requests: 1) { @transport.close } if @transport && seconds.positive?
      rescue Error
        # A failed DELETE must not replace a completed read.
        nil
      ensure
        @transport = nil
      end

      private

      def connect
        return if @transport
        transport =
          if @implementation == :sdk
            # The SDK's relative "mcp/client" autoload can resolve to another plugin's file.
            directory = Gem.loaded_specs.fetch("mcp").full_gem_path
            require File.join(directory, "lib/mcp/client")
            require File.join(directory, "lib/mcp")
            ::MCP::Client::HTTP.new(
              url: @server.endpoint,
              max_message_bytes: SiteSetting.chatbot_mcp_response_bytes,
              max_reconnection_wait: 0.01,
            ) { |builder| @http.install(builder) }
          else
            CompatibilityTransport.new(@server.endpoint, @http)
          end
        transport.connect(client_info: INFO, mode: :auto)
        @protocol_version = transport.protocol_version
        @transport = transport
      end

      def rpc(method, params)
        id = SecureRandom.uuid
        response =
          @transport.send_request(
            request: {
              jsonrpc: "2.0",
              id: id,
              method: method,
              params: params,
            },
          )
        unless response.is_a?(Hash) && response["jsonrpc"] == "2.0" && response["id"] == id &&
                 !response.key?("error") && response["result"].is_a?(Hash)
          raise Error, :protocol
        end
        result = response["result"]
        serialized = JSON.generate(result, max_nesting: 32)
        @server.check_response!(serialized)
        result
      end

      def limit(seconds:, requests:, total_bytes: nil)
        bytes = SiteSetting.chatbot_mcp_response_bytes
        @http.limit(
          seconds: [seconds, @server.timeout_seconds].min,
          requests: requests,
          body_bytes: bytes,
          total_bytes: total_bytes || bytes,
        ) { yield }
      rescue Error
        raise
      rescue BoundedHttp::Error => error
        raise Error.new(error.code, retry_after: error.retry_after), cause: nil
      rescue StandardError => error
        # Never propagate SDK exceptions, which can hold headers, bodies or arguments.
        cause = error.respond_to?(:original_error) ? error.original_error : error
        code = cause.is_a?(Faraday::TimeoutError) ? :timeout : :protocol
        raise Error.new(code), cause: nil
      end
    end
  end
end
