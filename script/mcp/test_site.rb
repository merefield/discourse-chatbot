# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class TestSite
      attr_reader :opts, :bot

      def self.open
        raise "Use an empty, isolated test database" unless Rails.env.test? && !Server.exists?
        if SiteSetting.chatbot_system_one_key.present? ||
             (
               SiteSetting.respond_to?(:chatbot_openai_decisions_key) &&
                 SiteSetting.chatbot_openai_decisions_key.present?
             )
          raise "Remove decision credentials first"
        end
        if SiteSetting.respond_to?(:chatbot_decision_provider) &&
             SiteSetting.chatbot_decision_provider != "none"
          raise "Run the baseline with decisions off"
        end
        ActiveRecord::Base.transaction do
          yield new
          raise ActiveRecord::Rollback
        end
      end

      def initialize
        suffix = SecureRandom.hex(4)
        actor =
          User.create!(
            username: "reader_#{suffix}",
            email: "reader_#{suffix}@example.org",
            active: true,
            approved: true,
          )
        group = Group.create!(name: "readers_#{suffix}")
        group.add(actor)
        SiteSetting.chatbot_enabled = true
        SiteSetting.chatbot_mcp_enabled = true
        SiteSetting.chatbot_system_one_tool_selection_enabled = true
        SiteSetting.chatbot_low_trust_groups = group.id.to_s
        SiteSetting.chatbot_tools_low_trust = "calculate"
        SiteSetting.chatbot_open_ai_model_low_trust = "gpt-4.1-mini"
        SiteSetting.chatbot_llm_provider = "open_ai"
        category =
          Category.create!(name: "Public documentation #{suffix}", user: Discourse.system_user)
        topic =
          ::Topic.create!(
            user: actor,
            title: "Synthetic documentation request #{suffix}",
            category: category,
          )
        @post =
          ::Post.create!(
            topic: topic,
            user: actor,
            raw: "Public documentation request",
            cooked: "<p>Documentation</p>",
            skip_validation: true,
          )
        @opts = {
          user_id: actor.id,
          bot_user_id: Discourse.system_user.id,
          trust_level: "low",
          type: POST,
          topic_or_channel_id: topic.id,
          category_id: category.id,
          reply_to_message_or_post_id: @post.id,
          original_post_number: 1,
        }
      end

      def ask(query, client)
        @post.update_columns(raw: query)
        @bot = Bot.new(opts, true, answer_client: client)
        bot.get_response(Post::PostPromptUtils.create_prompt(opts), opts)
      end

      def refresh(server)
        Jobs::ChatbotMcpRefresh.new.execute(server_id: server.id, generation: server.generation)
        server.reload
      end
    end
  end
end
