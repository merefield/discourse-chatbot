# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class Execution
      attr_reader :budget, :calls, :cache_hits

      def initialize
        @budget = Budget.new
        @connections = {}
        @calls = []
        @failures = Hash.new(0)
        @counts = Hash.new(0)
        @results = {}
        @cache_hits = 0
      end

      def run(binding, input, strict: false, &authorize)
        started = Mcp.now
        arguments = binding.schema.arguments(input)
        key = [binding.server.id, binding.id, JSON.generate(Mcp.canonical(arguments))]
        authorize.call
        if @results.key?(key)
          @cache_hits += 1
          raise Error, :already_retrieved
        end
        raise Error, :stopped if @failures[key] >= 3
        raise Error, :call_limit if @counts[binding.id] >= binding.max_calls
        tokens = budget.allowance(binding)
        raise Error, :evidence_limit if tokens < 32
        server = binding.server
        remote = @connections[server.id] ||= Connection.new(server)
        before = remote.http.bytes
        raw =
          budget.measure do |remaining|
            @counts[binding.id] += 1
            remote.call(binding.tool.remote_name, arguments, seconds: remaining, &authorize)
          end
        authorize.call
        result = Formatter.new(binding, tokens: tokens, strict: strict).format(raw)
        budget.retain(result.content)
        @results[key] = result
      rescue BoundedHttp::Error => error
        @failures[key] += error.code == "tool_error" ? 1 : 3 if key
        if server && error.retry_after
          Server.where(id: server.id, generation: server.generation).update_all(
            retry_at: error.retry_after.seconds.from_now,
          )
        end
        failure = error.code
        raise
      ensure
        @calls << {
          server: binding.server.id,
          alias: binding.local_name,
          duration_ms: ((Mcp.now - started) * 1000).round,
          raw_bytes: remote ? remote.http.bytes - before : 0,
          failure: failure,
          **(result&.summary || {}),
        }.compact
      end

      def close
        deadline = Mcp.now + budget.remaining_seconds
        @connections.each_value { |client| client.close(seconds: [deadline - Mcp.now, 1].min) }
        @connections.clear
      end
    end
  end
end
