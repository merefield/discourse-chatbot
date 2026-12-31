# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    # Short-lived admin samples are site- and operator-scoped. Sidekiq receives only an opaque ID.
    class Probe
      def initialize(admin_id, id = SecureRandom.hex(16))
        raise Error, :invalid_arguments unless id.match?(/\A[0-9a-f]{32}\z/)
        @admin_id = admin_id
        @id = id
        @key =
          "chatbot-mcp-test:#{RailsMultisite::ConnectionManagement.current_db}:#{admin_id}:#{id}"
      end

      def schedule(binding, input)
        check!(binding)
        binding.schema.arguments(input)
        Discourse.cache.write(
          "#{@key}:request",
          [binding.id, stamp(binding), input],
          expires_in: 2.minutes,
        )
        Jobs.enqueue(:chatbot_mcp_test, admin_id: @admin_id, test_id: @id)
        @id
      end

      def run
        id, version, input = Discourse.cache.read("#{@key}:request")
        return unless id
        Discourse.cache.delete("#{@key}:request")
        binding = Binding.find_by(id: id)
        execution = Execution.new
        check!(binding, version)
        result = execution.run(binding, input) { check!(Binding.find_by(id: id), version) }
        store(
          status: "complete",
          sources: result.sources,
          excerpt: result.content.first(1200),
          **execution.calls.last,
        )
      rescue BoundedHttp::Error => error
        store(status: "failed", failure: error.code)
      ensure
        execution&.close
      end

      def result
        Discourse.cache.read(@key) || { status: "pending" }
      end

      private

      def stamp(binding)
        [binding.updated_at.to_f, binding.approved_fingerprint, binding.server.generation]
      end

      def store(details)
        Discourse.cache.write(@key, details, expires_in: 2.minutes)
      end

      def check!(binding, version = nil)
        if !Mcp.active? || !User.exists?(id: @admin_id, admin: true, active: true) ||
             !binding&.enabled || !binding.approved? || binding.server.blocked? ||
             (version && stamp(binding) != version)
          raise Error, :review_required
        end
      end
    end
  end
end
