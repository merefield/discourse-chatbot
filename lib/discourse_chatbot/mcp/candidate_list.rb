# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class CandidateList
      attr_reader :reasons, :selected, :definition_tokens, :policy, :required_name

      def initialize(audience, local_names, bindings: nil, policy: nil)
        @audience = audience
        @local_names = local_names.to_set
        @reserved =
          (local_names + DiscourseChatbot::Tool::BUILT_IN_TOOL_NAMES.to_a).map(&:downcase).to_set
        @policy = policy || Policy.for(audience.category_id)
        @required_name = @policy&.name
        @reasons = {}
        @selected = []
        @definition_tokens = 0
        @positions = {}
        @words = words(audience.question.first(4000))
        rank(bindings || Binding.preload(tool: :server).to_a)
      end

      def self.exclusion(binding, audience)
        return "disabled" unless Mcp.active? && binding.enabled && binding.server.enabled
        return "unavailable" unless binding.tool.available
        return "review_required" unless binding.approved?
        return "expired" if binding.server.expired?
        return "unavailable" if binding.server.blocked?
        audience.exclusion(binding)
      end

      def missing_requirement?
        return false unless policy
        return true if policy.conflict?
        return !@local_names.include?(required_name) unless policy.binding_id
        selected.none? { |binding| binding.id == policy.binding_id }
      end

      def fits?(name)
        count, tokens = @positions.fetch(name)
        count <= SiteSetting.chatbot_mcp_candidate_limit &&
          tokens <= SiteSetting.chatbot_mcp_definition_tokens
      end

      private

      def rank(bindings)
        eligible =
          bindings.reject do |binding|
            reason = self.class.exclusion(binding, @audience)
            reason = "name_collision" if @reserved.include?(binding.local_name.downcase)
            @reasons[binding.local_name] = reason if reason
          end
        ordered =
          eligible.sort_by do |binding|
            text = [binding.local_name, binding.purpose, binding.keywords].join(" ")
            [
              binding.id == policy&.binding_id ? 0 : 1,
              -binding.priority,
              -(@words & words(text)).size,
              binding.local_name,
            ]
          end
        ordered.each do |binding|
          if selected.length >= SiteSetting.chatbot_mcp_candidate_limit
            @reasons[binding.local_name] = "candidate_limit"
            next
          end
          cost = Budget.definition_cost(binding.definition)
          if @definition_tokens + cost > SiteSetting.chatbot_mcp_definition_tokens
            @reasons[binding.local_name] = "definition_limit"
          else
            @definition_tokens += cost
            selected << binding
            @positions[binding.local_name] = [selected.size, @definition_tokens]
          end
        rescue Error => error
          @reasons[binding.local_name] = error.code
        end
      end

      def words(text)
        text.downcase.scan(/[[:alnum:]]+/).uniq
      end
    end
  end
end
