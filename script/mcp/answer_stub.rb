# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class AnswerStub
      attr_reader :names, :outputs, :sizes

      def initialize(calls, allowed:)
        @calls = calls
        @allowed = allowed
        @sizes = []
        @outputs = []
      end

      def chat(parameters:)
        @names = Array(parameters[:tools]).map { |tool| tool.fetch(:function).fetch("name") }
        @sizes << JSON.generate(parameters).bytesize
        raise "An unapproved definition was sent" unless (@names - @allowed).empty?
        if @sizes.one? && @calls.any?
          calls =
            @calls.map.with_index do |(name, arguments), index|
              raise "Required definition missing" if @names.exclude?(name)
              {
                "type" => "function",
                "id" => "lookup_#{index}",
                "function" => {
                  "name" => name,
                  "arguments" => JSON.generate(arguments),
                },
              }
            end
          return(
            {
              "choices" => [
                { "finish_reason" => "tool_calls", "message" => { "tool_calls" => calls } },
              ],
            }
          )
        end
        @outputs = parameters[:messages].select { |message| message[:role] == "tool" }
        unless @outputs.pluck(:tool_call_id) == @calls.each_index.map { |index| "lookup_#{index}" }
          raise "Invalid call pairs"
        end
        {
          "choices" => [
            { "finish_reason" => "stop", "message" => { "content" => "Synthetic answer" } },
          ],
        }
      end
    end
  end
end
