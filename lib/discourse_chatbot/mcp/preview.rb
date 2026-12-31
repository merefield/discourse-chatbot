# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class Preview
      def initialize(opts)
        @kind = opts[:kind]
        raise Error, :invalid_audience if %w[topic channel dm pm].exclude?(@kind)
        @actor =
          if opts[:username].present?
            User.find_by(username_lower: opts[:username].strip.downcase)
          elsif opts[:user_id].present?
            User.find_by(id: opts[:user_id])
          end
        if opts[:username].present? || opts[:user_id].present?
          raise Error, :invalid_audience unless @actor&.active? && !@actor.suspended?
          @band = EventEvaluation.new.trust_level(@actor.id)
        else
          @band = opts[:band]
          raise Error, :invalid_audience if TRUST_LEVELS.exclude?(@band)
        end
        if @kind == "channel"
          @channel = ::Chat::Channel.find_by(id: opts[:channel_id])
          if !@channel&.category_channel? ||
               (@actor && !@actor.guardian.can_preview_chat_channel?(@channel))
            raise Error, :invalid_audience
          end
          @category = @channel.chatable
        elsif @kind == "topic"
          @category = Category.find_by(id: opts[:category_id])
          if !@category || (@actor && !@actor.guardian.can_see_category?(@category))
            raise Error, :invalid_audience
          end
        end
        @query = opts[:query].to_s.first(4000)
      end

      def effective
        audience =
          Audience.new(
            user: @actor,
            band: @band,
            kind: @kind,
            category: @category,
            target: @channel&.id,
            query: @query,
          )
        local = local_tools
        list = CandidateList.new(audience, local)
        {
          band: @band,
          local: local,
          selected: list.selected.map(&:local_name),
          excluded: list.reasons,
          required: list.required_name,
          missing_requirement: list.missing_requirement?,
          tokens: list.definition_tokens,
          selector:
            SiteSetting.chatbot_system_one_tool_selection_enabled && DecisionClient.configured?,
        }
      end

      private

      def local_tools
        return [] unless @band
        opts = {
          user_id: @actor&.id,
          trust_level: @band,
          category_id: @category&.id,
          topic_or_channel_id: @channel&.id,
          private: %w[pm dm].include?(@kind),
          type: %w[topic pm].include?(@kind) ? POST : MESSAGE,
        }
        Bot.local_tools(opts).map(&:name)
      end
    end
  end
end
