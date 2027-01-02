# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    # Request-bound adapters must never participate in zero-argument extension discovery.
    class RemoteTool
      attr_reader :binding

      def initialize(binding, turn)
        @binding = binding
        @turn = turn
      end

      def name
        binding.local_name
      end

      def definition
        binding.definition
      end

      def requires_user_intent?
        false
      end

      def process(args)
        @turn.invoke(binding, args)
      end
    end
  end
end
