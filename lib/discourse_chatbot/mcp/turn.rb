# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class Turn
      attr_reader :candidates, :execution, :failure

      def self.build(opts, local_names)
        return unless Mcp.active?
        audience = Audience.resolve(opts)
        if audience
          list = CandidateList.new(audience, local_names)
        else
          audience = Audience.for_decline(opts)
          return unless audience
          list = CandidateList.new(audience, [], bindings: [])
        end
        new(opts, audience, list) if list.selected.any? || list.policy || list.reasons.any?
      end

      def initialize(opts, audience, candidates)
        @opts = opts
        @audience = audience
        @candidates = candidates
        @policy_stamp = candidates.policy&.attributes
        @execution = Execution.new
        @sources = {}
        @omitted = Set.new
        @used = {}
        @failure = "unavailable" if candidates.missing_requirement?
        @remote = candidates.selected.index_by(&:local_name)
      end

      def tools
        candidates.selected.map { |binding| RemoteTool.new(binding, self) }
      end

      def required_name
        candidates.required_name
      end

      def strict?
        candidates.policy&.strict?
      end

      def remote?(name)
        @remote.key?(name)
      end

      def sources
        @sources.except(*@omitted).values.flatten.uniq
      end

      def instruction
        return if @remote.empty?
        text = I18n.t("chatbot.mcp.retrieval")
        text += " " + I18n.t("chatbot.mcp.strict") if strict?
        text
      end

      def prefetch_call
        binding = @remote[required_name]
        return unless binding&.allow_prefetch && binding.exposed_inputs.one?
        return if %w[pm dm].include?(@audience.destination.first)
        key = binding.exposed_inputs.first
        return unless binding.definition.dig("parameters", "properties", key, "type") == "string"
        query = @audience.question.strip
        return if query.blank? || query.bytesize > 2048 || query.match?(/\[quote|^[[:blank:]]*>/i)
        {
          "id" => "call_#{SecureRandom.hex(10)}",
          "type" => "function",
          "function" => {
            "name" => required_name,
            "arguments" => JSON.generate(key => query),
          },
        }
      end

      def invoke(binding, arguments)
        required = binding.local_name == required_name
        result =
          execution.run(binding, arguments, strict: strict? && required) do
            raise Error, :revoked if revoked_bindings([binding]).any?
          end
        @used[binding.id] = binding
        if required
          @fulfilled = true
          if strict?
            @evidence = Evidence.new(@audience.question, result.rows)
            @failure = "empty" unless @evidence.relevant?
          end
        end
        answer(result.content, result.sources)
      rescue BoundedHttp::Error => error
        if required && !@fulfilled
          if error.code == "empty"
            @fulfilled = true
            @failure = "empty" if strict?
          else
            @failure = "unavailable"
          end
        end
        answer(execution.budget.status(error.code), [])
      end

      def validate_calls!(calls)
        @ids ||= Set.new
        calls.each do |call|
          id = call["id"]
          unless id.is_a?(String) && id.present? && id.bytesize <= 256 && @ids.add?(id)
            raise Bot::ChainLimitError, "Invalid tool call identifier"
          end
          arguments = call.dig("function", "arguments").to_s
          if arguments.bytesize > 16_384 || Mcp.binary_text?(arguments)
            raise Bot::TokenBudgetError, "Tool arguments exceed the text budget"
          end
        end
      end

      def called(name, id, urls)
        return unless remote?(name)
        @sources[id] = urls
        @required_id ||= id if name == required_name
      end

      def local_success(name)
        @fulfilled = true if required_name == name && !remote?(name)
      end

      def pending?
        required_name.present? && !@fulfilled
      end

      def revalidate!(offer_tools: false)
        revoked = revoked_bindings(offer_tools ? @remote.values : @used.values)
        if revoked.any? { |binding| @used.key?(binding.id) || binding.local_name == required_name }
          raise Error, :revoked
        end
        names = revoked.map(&:local_name)
        names.each { |name| candidates.reasons[name] = "revoked" }
        names
      rescue Error
        @failure = "unavailable"
        raise
      end

      def refusal
        I18n.t("chatbot.mcp.#{failure || "unavailable"}")
      end

      def grounded?(content, urls)
        return true unless strict?
        return true if @evidence && @evidence.supports?(content, urls)
        @failure = "empty"
        false
      end

      def fit!(parameters, use_tools:)
        budget = execution.budget
        if !use_tools
          parameters.delete(:tools)
          parameters.delete(:tool_choice)
        end
        removed = []
        @remote.keys.reverse_each do |name|
          break if candidates.fits?(name) && budget.fits?(parameters)
          next if name == required_name || !parameters[:tools]
          unless parameters[:tools].any? { |tool|
                   (tool[:name] || tool.dig(:function, "name")) == name
                 }
            next
          end
          parameters[:tools] = parameters[:tools].reject do |tool|
            (tool[:name] || tool.dig(:function, "name")) == name
          end
          choice = parameters[:tool_choice]
          if choice.is_a?(Hash) && choice[:tools]
            choice[:tools] = choice[:tools].reject { |tool| tool[:name] == name }
            parameters[:tool_choice] = "none" if choice[:tools].empty?
          end
          if parameters[:tools].empty?
            parameters.delete(:tools)
            parameters.delete(:tool_choice)
          end
          removed << name
          candidates.reasons[name] = "context_limit"
        end
        messages = parameters[:messages] || parameters[:input]
        messages.reverse_each do |message|
          key = message[:role] == "tool" ? :content : :output
          id = message[:tool_call_id] || message[:call_id]
          next unless @sources.key?(id) && id != @required_id && message.key?(key)
          next if !@omitted.include?(id) && budget.fits?(parameters)
          @omitted << id
          message[key] = '{"status":"omitted"}'
        end
        budget.record!(parameters)
        removed
      end

      def finish(usage, selected, selection = nil)
        execution.close
        budget = execution.budget
        Event.create!(
          action: "turn",
          details: {
            selected: @remote.keys & selected,
            selected_count: (@remote.keys & selected).size,
            excluded_count: candidates.reasons.size,
            excluded: candidates.reasons.values.tally,
            decision:
              selection&.slice(
                :provider,
                :model,
                :duration_ms,
                :outcome,
                :reason,
                :usage,
                :request_bytes,
                :request_count,
                :question_count,
                :status,
                :threshold,
              ),
            cache_hits: execution.cache_hits,
            definition_tokens: candidates.definition_tokens,
            sent_definition_tokens: budget.sent_definition_tokens,
            calls: execution.calls,
            peak_input: budget.peak,
            peak_bytes: budget.peak_bytes,
            total_input: budget.total,
            evidence_tokens: budget.evidence,
            failure: failure,
            usage: usage,
          }.compact,
        )
      rescue StandardError => error
        Rails.logger.warn("Chatbot MCP audit unavailable (#{error.class})")
      end

      private

      def answer(content, urls)
        { answer: { result: content, explicit_sources: true, non_post_urls_found: urls } }
      end

      def revoked_bindings(bindings)
        ActiveRecord::Base.uncached do
          audience = Audience.resolve(@opts)
          unless audience && audience.destination == @audience.destination &&
                   audience.query == @audience.query &&
                   Policy.for(audience.category_id)&.attributes == @policy_stamp
            raise Error, :revoked
          end

          return [] if bindings.empty?
          records = Binding.preload(tool: :server).where(id: bindings.map(&:id)).index_by(&:id)
          bindings.reject do |binding|
            current = records[binding.id]
            current && candidates.fits?(binding.local_name) &&
              current.updated_at == binding.updated_at &&
              current.fixed_arguments == binding.fixed_arguments &&
              current.server.generation == binding.server.generation &&
              current.approved_fingerprint == binding.approved_fingerprint &&
              !CandidateList.exclusion(current, audience)
          end
        end
      end
    end
  end
end
