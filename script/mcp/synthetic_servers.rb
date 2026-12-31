# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    # Local protocol peers with independent schemas. Only the benchmark creates these records.
    class SyntheticServers
      QUERY = "How can I install the device?"
      PASSAGE = "Install the device with the supplied cable."
      REQUIRED = "manual"
      SECOND = "handbook"
      PURPOSE = "Find installation instructions for a device."
      PAGE_SIZE = 100
      FIXED = { "sections" => %w[installation], "retired" => false }.freeze
      MAPPING = {
        "collection" => "matches",
        "text" => "excerpt",
        "title" => "heading",
        "url" => "href",
      }.freeze
      NESTED_MAPPING = {
        "collection" => "data.rows",
        "text" => "body",
        "title" => "label",
        "url" => "source.link",
      }.freeze

      attr_reader :servers, :catalogues, :approved, :calls, :lists, :raw_results, :size

      def initialize(site, server_count, size, seed)
        @site = site
        @size = size
        @seed = seed
        @approved = {}
        @lists = 0
        @catalogues = {}
        @servers =
          Array.new(server_count) do |index|
            name = "library-#{index}"
            server =
              Server.create!(name: name, endpoint: "https://#{name}.example.org/mcp", enabled: true)
            @catalogues[server.id] = catalogue(index)
            serve(server, index)
            server
          end
      end

      def discover
        servers.each do |server|
          connection = Connection.new(server)
          begin
            checked = {}
            snapshot = connection.catalogue.map { |entry| Tool.snapshot(entry, checked: checked) }
            raise "Incomplete catalogue" unless snapshot.size == size
          ensure
            connection.close
          end
        end
      end

      def publish
        servers.each do |server|
          @site.refresh(server)
          raise "Discovery failed" if server.last_error || server.tools.count != size
        end
      end

      def approve(count)
        tools =
          servers.flat_map do |server|
            server
              .tools
              .order(:remote_name)
              .to_a
              .sort_by { |tool| tool.remote_name == "search" ? 0 : 1 }
          end
        # The official lookup is deliberately the final tool in discovery order.
        first = tools.find { |tool| tool.remote_name == "search" }
        second =
          tools.find { |tool| tool.server_id != first.server_id && tool.remote_name == "search" }
        second ||= tools.find { |tool| tool.id != first.id }
        records = [first, second, *tools].compact.uniq(&:id).first(count)
        rows = []
        records.each_with_index do |tool, index|
          local_name = [REQUIRED, SECOND][index] || format("optional_%04d", index)
          next if approved.key?(local_name)
          nested = nested?(tool.server_id)
          binding =
            Binding.new(
              tool: tool,
              local_name: local_name,
              purpose: PURPOSE,
              exposed_inputs: [nested ? "term" : "query"],
              fixed_arguments: FIXED,
              result_mapping: nested ? NESTED_MAPPING : MAPPING,
              enabled: true,
              public_data: true,
              bands: ["low"],
              category_ids: [@site.opts[:category_id]],
              priority: [-1000, 100][index] || 0,
            )
          binding.approve!(tool.fingerprint)
          if index < 2
            binding.save!
            if index.zero?
              Policy.create!(
                category_id: @site.opts[:category_id],
                binding: binding,
                mode: "strict",
              )
            end
          else
            # The optional rows use the same reviewed schemas and fixed values as the first two.
            rows << binding.attributes.except("id", "created_at", "updated_at")
          end
          @approved[local_name] = binding
        end
        Binding.insert_all!(rows) if rows.any?
      end

      def prepare(result_bytes)
        @calls = Hash.new(0)
        @raw_results = []
        @result_bytes = result_bytes
      end

      def top_source(server, rank = 0)
        "https://#{server.name}.example.org/guide/#{rank}"
      end

      def expected
        approved.values.first(2)
      end

      def batch
        lookups =
          expected.map { |binding| [binding.local_name, { binding.exposed_inputs.first => QUERY }] }
        lookups << lookups.last if lookups.any?
        lookups
      end

      def result(server_id, bytes)
        @responses ||= {}
        @responses[[server_id, bytes]] ||= begin
          server = servers.find { |entry| entry.id == server_id }
          filler =
            "Step #{Random.new(@seed).rand(100..999)}. Read the guide before connecting the device. "
          text = PASSAGE + " " + (filler * (bytes / filler.bytesize + 1)).byteslice(0, bytes)
          rows =
            Array.new(6) do |index|
              body = index.zero? ? text : "Alternative instructions #{index}."
              title = "Installation #{index}"
              link = top_source(server, index)
              if nested?(server.id)
                { label: title, body: body, source: { link: link } }
              else
                { heading: title, excerpt: body, href: link }
              end
            end
          if nested?(server.id)
            { "content" => [{ "type" => "text", "text" => JSON.generate(data: { rows: rows }) }] }
          else
            { "structuredContent" => { "matches" => rows.map(&:stringify_keys) }, "content" => [] }
          end
        end
      end

      private

      def nested?(id)
        servers.second&.id == id
      end

      def catalogue(index)
        input = index == 1 ? "term" : "query"
        Array.new(size) do |number|
          {
            "name" => number == size - 1 ? "search" : format("lookup_%04d", number),
            "description" => "Search a collection of synthetic reference documents. " * 20,
            "annotations" => {
              "readOnlyHint" => true,
            },
            "inputSchema" => {
              "type" => "object",
              "required" => [input, "sections", "retired"],
              "properties" => {
                input => {
                  "type" => "string",
                },
                "sections" => {
                  "type" => "array",
                  "items" => {
                    "type" => "string",
                  },
                },
                "retired" => {
                  "type" => "boolean",
                },
                "options" => {
                  "type" => "object",
                  "properties" => {
                    "bounds" => {
                      "type" => "array",
                      "items" => {
                        "type" => "number",
                      },
                    },
                  },
                },
              },
            },
          }
        end
      end

      def serve(server, index)
        WebMock
          .stub_request(:post, server.endpoint)
          .to_return do |request|
            packet = JSON.parse(request.body)
            params = packet.fetch("params", {})
            result =
              case packet["method"]
              when "server/discover"
                { supportedVersions: ["2026-07-28"], capabilities: { tools: {} } }
              when "tools/list"
                @lists += 1
                offset = params.fetch("cursor", "0").to_i
                page = { tools: catalogues.fetch(server.id).slice(offset, PAGE_SIZE) }
                page[:nextCursor] = (offset + PAGE_SIZE).to_s if offset + PAGE_SIZE < size
                page
              when "tools/call"
                unless expected.any? { |binding|
                         binding.tool.server_id == server.id &&
                           binding.tool.remote_name == params["name"]
                       }
                  raise "Unapproved call"
                end
                unless params.fetch("arguments") ==
                         FIXED.merge((index == 1 ? "term" : "query") => QUERY)
                  raise "Unexpected arguments"
                end
                @calls[server.name] += 1
                raw = result(server.id, @result_bytes)
                @raw_results << JSON.generate(raw)
                raw
              else
                raise "Unexpected method"
              end
            {
              headers: {
                "Content-Type" => "application/json",
              },
              body: JSON.generate(jsonrpc: "2.0", id: packet.fetch("id"), result: result),
            }
          end
      end
    end
  end
end
