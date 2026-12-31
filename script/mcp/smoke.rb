# frozen_string_literal: true

require_relative "answer_stub"
require_relative "test_site"

module DiscourseChatbot
  module Mcp
    class Smoke
      def initialize(config)
        @config = config
        @servers = {}
        @approved = []
        @observations = []
        @decisions = 0
      end

      def run
        configurations = @config.fetch("servers")
        raise "Supply two public servers" unless configurations.size == 2
        guard =
          TracePoint.new(:call, :return) do |trace|
            if trace.event == :return && trace.method_id == :perform &&
                 trace.defined_class == BoundedHttp
              (@stage[:methods] ||= []) << trace.self.last_method
            end
            if trace.event == :return && trace.method_id == :call &&
                 trace.defined_class == Connection && trace.return_value
              result = trace.return_value
              @stage[:shape] = shape(
                result["structuredContent"] || result.dig("content", 0, "text"),
              )
            end
            next unless trace.event == :call
            if trace.method_id == :evaluate &&
                 %w[
                   DiscourseChatbot::SystemOneClient
                   DiscourseChatbot::OpenaiDecisionsClient
                 ].include?(trace.defined_class.to_s)
              @decisions += 1
              raise "Unexpected decision service"
            end
          end
        TestSite.open do |site|
          @site = site
          guard.enable do
            configurations.each { |entry| discover(entry) }
            next if @config["discover_only"]
            check_definitions
            first, second = configurations
            source = search(first)
            fetch(first, source) if source
            search(second)
            @servers[first["name"]]&.update!(enabled: false)
            @approved.reject! { |binding| binding.server.id == @servers[first["name"]]&.id }
            check_definitions
            search(second, again: true) if @servers[second["name"]]
          end
        end
        raise "Unexpected decision calls" if @decisions.nonzero?
        abort "One or more live stages unverified" if @observations.any? { |row| row[:error] }
      ensure
        puts JSON.pretty_generate(decision_calls: @decisions, stages: @observations)
      end

      private

      def shape(value, depth = 0)
        return value.class.name if depth > 3
        case value
        when Hash
          value
            .first(12)
            .to_h
            .select { |name, _| name.match?(/\A[[:alnum:]_-]{1,80}\z/) }
            .transform_values { |child| shape(child, depth + 1) }
        when Array
          [shape(value.first, depth + 1)]
        when String
          return "String" unless depth.zero? && value.lstrip.start_with?("[", "{")
          shape(JSON.parse(value, max_nesting: 32), depth + 1)
        else
          value.class.name
        end
      rescue JSON::ParserError
        "String"
      end

      def observe(entry, stage)
        @stage = { server: entry["name"], stage: stage }
        started = Mcp.now
        yield
      rescue BoundedHttp::Error => error
        @stage[:error] = error.code
        raise if error.code == "rate_limited"
        nil
      rescue KeyError, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound => error
        @stage[:error] = error.class.name
        nil
      ensure
        @observations << @stage.merge(duration_ms: ((Mcp.now - started) * 1000).round)
      end

      def discover(entry)
        observe(entry, "discover") do
          server =
            Server.create!(
              name: entry.fetch("name"),
              endpoint: entry.fetch("endpoint"),
              enabled: true,
            )
          @site.refresh(server)
          @stage[:bytes] = server.last_bytes
          raise Error, server.last_error if server.last_error
          @stage.merge!(
            protocol: server.protocol_version,
            bytes: server.last_bytes,
            count: server.tools.count,
            schemas:
              server
                .tools
                .limit(50)
                .to_h do |tool|
                  [
                    tool.remote_name,
                    {
                      required: tool.input_schema["required"],
                      fields:
                        tool
                          .input_schema
                          .fetch("properties", {})
                          .transform_values { |field| field["type"] },
                    },
                  ]
                end,
          )
          @servers[server.name] = server
        end
      end

      def approve(server, spec)
        raise Error, :review_required unless spec.fetch("reviewed") == true
        tool = server.tools.find_by!(remote_name: spec.fetch("tool"))
        binding =
          tool.bindings.new(
            enabled: true,
            public_data: true,
            bands: ["low"],
            category_ids: [@site.opts[:category_id]],
            purpose: spec.fetch("purpose"),
            local_name: spec.fetch("alias"),
            exposed_inputs: spec.fetch("inputs").keys,
            fixed_arguments: spec.fetch("fixed", {}),
            result_mapping: spec.fetch("mapping", {}),
          )
        binding.approve!(tool.fingerprint)
        binding.save!
        @approved << binding
        binding
      end

      def check_definitions
        client = AnswerStub.new([], allowed: allowed)
        @site.ask("Public documentation only", client)
        raise "Unexpected definitions" unless client.names.sort == allowed.sort
        raise "Unexpected dispatch map" unless @site.bot.callable_tool_names.sort == allowed.sort
      end

      def allowed
        ["calculate"] + @approved.map(&:local_name)
      end

      def lookup(binding, arguments)
        client = AnswerStub.new([[binding.local_name, arguments]], allowed: allowed)
        @site.ask("Retrieve public documentation", client)
        raise "Unexpected dispatch map" unless @site.bot.callable_tool_names.sort == allowed.sort
        call = Event.where(action: "turn").last.details.fetch("calls").last
        @stage.merge!(call.except("server").symbolize_keys).merge!(request_bytes: client.sizes)
        raise Error, call["failure"] if call["failure"]
        raise Error, :evidence_limit if call["tokens"] > binding.max_result_tokens
        JSON.parse(client.outputs.first.fetch(:content)).fetch("passages")
      end

      def search(entry, again: false)
        server = @servers[entry["name"]]
        return unless server
        observe(entry, again ? "search_after_disable" : "search") do
          spec = entry.fetch("search")
          binding =
            (
              if again
                @approved.find { |item| item.local_name == spec["alias"] }
              else
                approve(server, spec)
              end
            )
          raise Error, :review_required unless binding
          rows = lookup(binding, spec.fetch("inputs"))
          row =
            rows.find do |item|
              item["url"] && entry.fetch("source_domains").include?(URI(item["url"]).host) &&
                item["text"].present? &&
                (!spec.dig("mapping", "title") || item["title"].present?) &&
                spec
                  .fetch("terms")
                  .any? do |term|
                    [item["title"], item["text"]].join(" ").downcase.include?(term.downcase)
                  end
            end
          raise Error, :source_check unless row
          @stage[:source_valid] = true
          row["url"]
        end
      end

      def fetch(entry, source)
        observe(entry, "fetch") do
          spec = entry.fetch("fetch")
          binding = approve(@servers.fetch(entry["name"]), spec)
          input =
            spec.fetch("inputs").transform_values { |value| value == "$source" ? source : value }
          begin
            lookup(binding, input)
            raise Error, :expected_long_document unless @stage[:truncated]
          ensure
            binding.update!(enabled: false)
            @approved.delete(binding)
            check_definitions
          end
        end
      end
    end
  end
end
