# frozen_string_literal: true

module DiscourseChatbot
  class DecisionClient
    MAX_QUESTIONS = 400
    MAX_RESPONSE_BYTES = 1024 * 1024

    def self.adapter
      case SiteSetting.chatbot_decision_provider
      when "jev"
        SystemOneClient
      when "openai_decisions"
        OpenaiDecisionsClient
      end
    end

    def self.configured?
      !!adapter&.configured?
    end

    def self.failure(error)
      error.is_a?(BoundedHttp::Error) ? error.code : error.class.name
    end

    def initialize
      @adapter = self.class.adapter&.new
    end

    def fits?(state:, questions:)
      @adapter && @adapter.class.configured? && questions.size.between?(1, MAX_QUESTIONS) &&
        @adapter.serialize(state, questions).bytesize <= SiteSetting.chatbot_decision_request_bytes
    rescue JSON::JSONError, BoundedHttp::Error
      false
    end

    def evaluate(state:, questions:)
      unless @adapter && @adapter.class == self.class.adapter && @adapter.class.configured?
        raise BoundedHttp::Error, :not_configured
      end
      @adapter.evaluate(state: state, questions: questions)
    end

    def metrics
      @adapter&.metrics || {}
    end

    class Adapter
      attr_reader :metrics

      def serialize(state, questions)
        JSON.generate(payload(state, questions), max_nesting: 50)
      end

      def evaluate(state:, questions:)
        @metrics = {}
        raise BoundedHttp::Error, :not_configured unless self.class.configured?
        raise BoundedHttp::Error, :question_limit unless questions.size.between?(1, MAX_QUESTIONS)
        body = serialize(state, questions)
        if body.bytesize > SiteSetting.chatbot_decision_request_bytes
          raise BoundedHttp::Error, :context_too_large
        end

        @request_id = SecureRandom.hex(8)
        @metrics = {
          provider: provider,
          model: model,
          question_count: questions.size,
          request_bytes: body.bytesize,
          request_count: 1,
        }
        client = BoundedHttp.new(endpoint, "Authorization" => "Bearer #{key}")
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        log("request")
        result = client.post_json(body, seconds: 15, body_bytes: MAX_RESPONSE_BYTES)
        raise BoundedHttp::Error, :invalid_response unless result.is_a?(Hash)
        actual = result.fetch("model")
        if !actual.is_a?(String) || !actual.match?(%r{\A[\w.\-:+/]{1,160}\z}) ||
             actual.include?(key)
          raise BoundedHttp::Error, :invalid_response
        end
        @metrics[:model] = actual
        @metrics[:usage] = usage(result["usage"]) if result["usage"].is_a?(Hash)
        answers = normalize(result.fetch("answers"))
        unless answers.is_a?(Hash) && answers.keys.sort == questions.keys.map(&:to_s).sort
          raise BoundedHttp::Error, :invalid_answers
        end
        questions.each do |name, question|
          next unless question.is_a?(Hash) && question[:type] == "choice"
          validate!(answers.fetch(name.to_s), question.fetch(:criteria).keys.map(&:to_s))
        end
        { "answers" => answers, "model" => actual, "usage" => @metrics[:usage] }
      rescue KeyError, NoMethodError, ArgumentError, TypeError, JSON::JSONError
        raise BoundedHttp::Error.new(:invalid_response), cause: nil
      ensure
        if started
          @metrics[:duration_ms] = (
            (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000
          ).round
          @metrics[:status] = client.status
          log("response")
        end
      end

      private

      def log(event)
        level = SiteSetting.chatbot_enable_verbose_rails_logging
        console = SiteSetting.chatbot_enable_verbose_console_logging
        return if !console && level == "off"
        entry = @metrics.except(:model).merge(event: event, request_id: @request_id)
        message = "Chatbot decision #{JSON.generate(entry)}"
        puts message if console
        if level != "off"
          Rails.logger.public_send(
            SiteSetting.chatbot_verbose_rails_logging_destination_level == "warn" ? :warn : :info,
            message,
          )
        end
      end

      def usage(raw)
        clean =
          counts(
            raw,
            %w[
              input_tokens
              output_tokens
              total_tokens
              cached_input_tokens
              cache_write_tokens
              cached_tokens
            ],
          )
        %w[input_tokens_details output_tokens_details].each do |part|
          next unless raw[part].is_a?(Hash)
          clean[part] = counts(raw[part], %w[cached_tokens cache_write_tokens reasoning_tokens])
        end
        clean
      end

      def counts(raw, names)
        raw.slice(*names).select { |_name, value| value.is_a?(Integer) && value >= 0 }
      end

      def validate!(answer, choices)
        raise BoundedHttp::Error, :refusal if answer.is_a?(Hash) && answer["type"] == "refusal"
        valid = ->(value) { value.is_a?(Numeric) && value.finite? && value.between?(0, 1) }
        probabilities = answer.fetch("probabilities")
        unless answer["type"] == "choice" && choices.include?(answer["choice"]) &&
                 valid.call(answer["confidence"]) && probabilities.is_a?(Hash) &&
                 probabilities.keys.sort == choices.sort && probabilities.values.all?(&valid) &&
                 (probabilities.values.sum - 1).abs < 0.01
          raise BoundedHttp::Error, :invalid_answers
        end
      end
    end
  end
end
