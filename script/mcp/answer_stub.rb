# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class AnswerStub
      attr_reader :names, :outputs, :sizes, :estimates, :definitions, :choices

      def initialize(calls, allowed:, answer: "Synthetic answer")
        @calls = calls
        @allowed = allowed
        @answer = answer
        @sizes = []
        @estimates = []
        @outputs = []
        @choices = []
      end

      def chat(parameters:)
        calls = capture(parameters)
        message = calls ? { "tool_calls" => calls } : { "content" => @answer }
        {
          "choices" => [{ "finish_reason" => calls ? "tool_calls" : "stop", "message" => message }],
        }
      end

      def responses
        self
      end

      def create(parameters:)
        calls = capture(parameters)
        output =
          if calls
            calls.map do |call|
              call["function"].merge("type" => "function_call", "call_id" => call["id"])
            end
          else
            [
              {
                "type" => "message",
                "role" => "assistant",
                "content" => [{ "type" => "output_text", "text" => @answer }],
              },
            ]
          end
        { "status" => "completed", "output" => output }
      end

      private

      def capture(parameters)
        definitions = Array(parameters[:tools])
        names = definitions.map { |tool| tool[:name] || tool.fetch(:function).fetch("name") }
        @names ||= names
        @definitions ||= definitions
        @choices << parameters[:tool_choice]
        serialized = JSON.generate(parameters)
        @sizes << serialized.bytesize
        @estimates << Budget.tokens(serialized)
        raise "An unapproved definition was sent" unless (names - @allowed).empty?
        raise "Duplicate definition" unless names.uniq == names
        raise "Prompt exceeded its envelope" unless Budget.new.fits?(parameters)
        if @sizes.one? && @calls.any?
          return(
            @calls.map.with_index do |(name, arguments), index|
              raise "Required definition missing" if names.exclude?(name)
              {
                "type" => "function",
                "id" => "lookup_#{index}",
                "function" => {
                  "name" => name,
                  "arguments" => JSON.generate(arguments),
                },
              }
            end
          )
        end
        messages = parameters[:messages] || parameters.fetch(:input)
        @outputs =
          messages.filter_map do |message|
            if message[:role] == "tool"
              message
            elsif message[:type] == "function_call_output"
              { tool_call_id: message[:call_id], content: message[:output] }
            end
          end
        unless @outputs.pluck(:tool_call_id) == @calls.each_index.map { |index| "lookup_#{index}" }
          raise "Invalid call pairs"
        end
        nil
      end
    end
  end
end
