# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class Audience
      attr_reader :category_id, :band, :query, :destination

      # A queued reply can lose its actor or band. Still honour a requirement at the destination.
      def self.for_decline(opts)
        id = opts[:reply_to_message_or_post_id]
        return unless id
        category =
          case opts[:type]
          when POST
            ::Post.find_by(id: id)&.topic&.category
          when MESSAGE
            channel = ::Chat::Message.find_by(id: id)&.chat_channel
            channel.chatable if channel&.category_channel?
          else
            return
          end
        new(user: nil, band: nil, kind: nil, category: category)
      end

      def self.resolve(opts)
        return if opts[:over_quota] || opts[:blocked_question]
        user = User.find_by(id: opts[:user_id], active: true)
        return if !user || user.suspended? || user.id == opts[:bot_user_id]
        band = EventEvaluation.new.trust_level(user.id)
        return unless band && band == opts[:trust_level]

        id = opts[:reply_to_message_or_post_id]
        if opts[:type] == POST
          post = ::Post.find_by(id: id, user_id: user.id)
          unless post && post.topic_id == opts[:topic_or_channel_id] &&
                   user.guardian.can_see_post?(post)
            return
          end
          topic = post.topic
          new(
            user: user,
            band: band,
            kind: topic.private_message? ? "pm" : "topic",
            category: topic.category,
            query: post.raw,
            target: topic.id,
          )
        elsif opts[:type] == MESSAGE
          message = ::Chat::Message.find_by(id: id, user_id: user.id)
          return unless message && user.guardian.can_see_chat_message?(message)
          channel = message.chat_channel
          if channel.id != opts[:topic_or_channel_id] || message.thread_id != opts[:thread_id]
            return
          end
          return if message.thread && !user.guardian.can_see_chat_thread?(message.thread)
          new(
            user: user,
            band: band,
            kind: channel.direct_message_channel? ? "dm" : "channel",
            category: channel.category_channel? ? channel.chatable : nil,
            query: message.message,
            target: channel.id,
            thread: message.thread_id,
          )
        end
      end

      def initialize(user:, band:, kind:, category: nil, query: "", target: nil, thread: nil)
        @groups = user ? GroupUser.where(user_id: user.id).pluck(:group_id) : []
        @band = band
        @query = query
        @kind = kind
        @category = category
        @category_id = category&.id
        @target = target
        @destination = [kind, @category_id, target, thread]
      end

      def question
        username = Regexp.escape(SiteSetting.chatbot_bot_user)
        query.sub(/\A[[:space:]]*@#{username}(?=[[:space:],:!?]|\z)[,:]?[[:space:]]*/i, "")
      end

      def exclusion(binding)
        return "trust_band" if binding.bands.exclude?(band)
        return "group" if binding.group_ids.any? && (@groups & binding.group_ids).empty?
        return "destination" unless destination_allowed?(binding)
        return "audience" unless binding.public_data || contained?(binding.group_ids)
        nil
      end

      private

      def destination_allowed?(binding)
        if @kind == "pm"
          return SiteSetting.chatbot_permitted_in_private_messages && binding.allow_pm
        end
        if %w[dm channel].include?(@kind)
          return false unless SiteSetting.chatbot_permitted_in_chat
          return binding.allow_dm if @kind == "dm"
        end
        unless SiteSetting.chatbot_permitted_all_categories ||
                 SiteSetting.chatbot_permitted_categories.split("|").include?(@category_id.to_s)
          return false
        end
        return binding.channel_ids.include?(@target) if @kind == "channel"
        @kind == "topic" && binding.category_ids.include?(@category_id)
      end

      def contained?(groups)
        return false unless @category&.read_restricted? && %w[topic channel].include?(@kind)
        @reader_groups ||= @category.category_groups.pluck(:group_id)
        @reader_groups.present? && (@reader_groups - groups).empty?
      end
    end
  end
end
