# frozen_string_literal: true

module DiscourseChatbot
  # Synthetic, deliberately reordered replies for exercising the two wire contracts offline.
  module DecisionFixture
    def self.reply(provider, labels, probability: 0.93)
      openai = provider == "openai_decisions"
      answers =
        labels.map do |name, value|
          alternatives =
            if name.to_s == "forum_scope"
              %w[in_scope out_of_scope unclear]
            else
              %w[relevant irrelevant unclear]
            end
          scores =
            alternatives.reverse.to_h do |option|
              [option, option == value ? probability : (1.0 - probability) / 2]
            end
          answer = { type: "choice", choice: value, confidence: 0.57 }
          if openai
            answer.merge(
              name: name.to_s,
              probabilities: scores.map { |choice, score| { value: choice, probability: score } },
            )
          else
            [name, answer.merge(probabilities: scores)]
          end
        end
      {
        model: openai ? "gpt-6-luna" : "jev-1.13.0",
        answers: openai ? answers.reverse : answers.to_h,
        usage: {
          input_tokens: 96,
          output_tokens: 10,
          input_tokens_details: {
            cached_tokens: 16,
            cache_write_tokens: 12,
          },
          output_tokens_details: {
            reasoning_tokens: 6,
          },
        },
      }
    end

    def self.state(body)
      body["state"] || body.fetch("input").first.fetch("content").first.fetch("data")
    end
  end
end
