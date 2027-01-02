# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class Budget
      attr_reader :calls, :seconds, :evidence, :peak, :total, :peak_bytes, :sent_definition_tokens

      # Estimate, never billed usage. Count non-ASCII bytes at full weight.
      def self.tokens(value)
        text = value.is_a?(String) ? value : value.to_json
        (text.bytesize + text.count("^ \t\r\n!-~") + (text.bytesize - text.length) + 1) / 2
      end

      def self.definition_cost(definition)
        chat = tokens(type: "function", function: definition)
        responses = tokens(definition.merge(type: "function", strict: false))
        [chat, responses].max + 1
      end

      def initialize
        @calls = @evidence = @peak = @total = @peak_bytes = 0
        @sent_definition_tokens = 0
        @seconds = 0.0
      end

      def remaining_seconds
        SiteSetting.chatbot_mcp_seconds - @seconds
      end

      def remaining_calls
        SiteSetting.chatbot_mcp_calls - @calls
      end

      def allowance(binding)
        remaining_ids = [SiteSetting.chatbot_chain_of_thought_max_tool_calls - @calls - 1, 0].max
        # Keep room for a minimal JSON status per ID, then reserve more if the first result fits.
        available = SiteSetting.chatbot_mcp_evidence_tokens - @evidence - remaining_ids
        subsequent = (remaining_calls - 1).clamp(0, remaining_ids)
        reserved = [subsequent * 19, [available - 32, 0].max].min
        [binding.max_result_tokens, SiteSetting.chatbot_mcp_result_tokens, available - reserved].min
      end

      def measure
        raise Error, :call_limit if remaining_calls <= 0
        raise Error, :time_limit if remaining_seconds <= 0
        @calls += 1
        started = Mcp.now
        yield remaining_seconds
      ensure
        @seconds += Mcp.now - started if started
      end

      def retain(text)
        @evidence += Budget.tokens(text)
      end

      def status(code)
        remaining = SiteSetting.chatbot_mcp_evidence_tokens - @evidence
        text = JSON.generate(status: code)
        text = "{}" if Budget.tokens(text) > remaining
        if Budget.tokens(text) > remaining
          raise Bot::TokenBudgetError, "Tool status exceeds the evidence limit"
        end
        retain(text)
        text
      end

      # The answer client uses Rails JSON escaping for the complete request.
      def fits?(parameters, serialized = parameters.to_json)
        output =
          (
            parameters[:max_output_tokens] || parameters[:max_completion_tokens] ||
              parameters[:max_tokens]
          ).to_i
        reserve = [SiteSetting.chatbot_mcp_reserve_tokens, output + 256].max
        serialized.bytesize <= SiteSetting.chatbot_mcp_request_bytes &&
          Budget.tokens(serialized) + reserve <= SiteSetting.chatbot_mcp_context_window
      end

      def check!(parameters)
        input = parameters.to_json
        unless fits?(parameters, input)
          raise Bot::TokenBudgetError, "Chatbot input exceeds its configured context limit"
        end
        input
      end

      def record!(parameters)
        input = check!(parameters)
        tokens = Budget.tokens(input)
        if parameters[:tools].present?
          @sent_definition_tokens = [@sent_definition_tokens, Budget.tokens(parameters[:tools])].max
        end
        @peak = [@peak, tokens].max
        @peak_bytes = [@peak_bytes, input.bytesize].max
        @total += tokens
      end
    end
  end
end
