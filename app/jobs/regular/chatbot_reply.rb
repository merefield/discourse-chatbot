# frozen_string_literal: true

# Job is triggered to respond to Message or Post appropriately, checking user's quota.
class ::Jobs::ChatbotReply < Jobs::Base
  TRANSIENT_PROVIDER_HTTP_STATUSES = [408, 409, 425, 429].freeze

  sidekiq_options retry: 5, dead: false

  sidekiq_retries_exhausted do |msg, ex|
    reply_and_thoughts = { reply: I18n.t("chatbot.errors.retries"), inner_thoughts: nil }
    opts = msg["args"].first.transform_keys(&:to_sym)
    opts.merge!(reply_and_thoughts)
    type = opts[:type]
    if type == ::DiscourseChatbot::POST
      reply_creator = ::DiscourseChatbot::Post::PostReplyCreator.new(opts)
    else
      reply_creator = ::DiscourseChatbot::Message::MessageReplyCreator.new(opts)
    end
    reply_creator.create
  end

  def execute(opts)
    type = opts[:type]
    bot_user_id = opts[:bot_user_id]
    reply_to_message_or_post_id = opts[:reply_to_message_or_post_id]
    over_quota = opts[:over_quota]

    bot_user = ::User.find_by(id: bot_user_id)
    if type == ::DiscourseChatbot::POST
      post = ::Post.find_by(id: reply_to_message_or_post_id)
    else
      message = ::Chat::Message.find_by(id: reply_to_message_or_post_id)
    end

    create_bot_reply = false

    reply_and_thoughts = { reply: "", inner_thoughts: nil }

    return unless bot_user

    permitted_categories = SiteSetting.chatbot_permitted_categories.split("|")

    if over_quota
      reply_and_thoughts[:reply] = I18n.t("chatbot.errors.overquota")
    elsif type == ::DiscourseChatbot::POST && post
      is_private_msg = post.topic.private_message?
      opts.merge!(is_private_msg: is_private_msg)

      if is_private_msg && !post.topic.topic_allowed_users.exists?(user_id: bot_user_id)
        post.topic.topic_allowed_users.create!(user_id: bot_user_id)
      end

      begin
        presence = PresenceChannel.new("/discourse-presence/reply/#{post.topic.id}")
        presence.present(user_id: bot_user_id, client_id: "12345")
      rescue StandardError
        # ignore issues with permissions related to communicating presence
      end

      if (is_private_msg && !SiteSetting.chatbot_permitted_in_private_messages)
        reply_and_thoughts[:reply] = I18n.t("chatbot.errors.forbiddeninprivatemessages")
      elsif is_private_msg && SiteSetting.chatbot_permitted_in_private_messages ||
            !is_private_msg && SiteSetting.chatbot_permitted_all_categories ||
            (permitted_categories.include? post.topic.category_id.to_s)
        create_bot_reply = true
      else
        if permitted_categories.size > 0
          reply_and_thoughts[:reply] = I18n.t("chatbot.errors.forbiddenoutsidethesecategories")
          permitted_categories.each_with_index do |permitted_category, index|
            if index == permitted_categories.size - 1
              reply_and_thoughts[:reply] += "##{Category.find_by(id: permitted_category).slug}"
            else
              reply_and_thoughts[:reply] += "##{Category.find_by(id: permitted_category).slug}, "
            end
          end
        else
          reply_and_thoughts[:reply] = I18n.t("chatbot.errors.forbiddenanycategory")
        end
      end
    elsif type == ::DiscourseChatbot::MESSAGE && message
      chat_channel_id = message.chat_channel_id
      chat_channel = ::Chat::Channel.find(chat_channel_id)

      is_direct_msg = chat_channel.chatable_type == "DirectMessage"

      chat_category_id = nil

      chat_category_id = chat_channel.chatable_id if chat_channel.chatable_type == "Category"

      #opts.merge!(is_direct_msg: is_direct_msg)

      if (is_direct_msg && !SiteSetting.chatbot_permitted_in_chat)
        reply_and_thoughts[:reply] = I18n.t("chatbot.errors.forbiddeninchat")
      elsif SiteSetting.chatbot_permitted_in_chat &&
            (
              is_direct_msg || (!is_direct_msg && SiteSetting.chatbot_permitted_all_categories) ||
                (chat_category_id && (permitted_categories.include? chat_category_id.to_s))
            )
        create_bot_reply = true
      else
        if chat_channel.chatable_type == "Category"
          if permitted_categories.size > 0
            reply_and_thoughts[:reply] = I18n.t("chatbot.errors.forbiddenoutsidethesecategories")
            permitted_categories.each_with_index do |permitted_category, index|
              if index == permitted_categories.size - 1
                reply_and_thoughts[:reply] += "##{Category.find_by(id: permitted_category).slug}"
              else
                reply_and_thoughts[:reply] += "##{Category.find_by(id: permitted_category).slug}, "
              end
            end
          else
            reply_and_thoughts[:reply] = I18n.t("chatbot.errors.forbiddenanycategory")
          end
        end
      end
      begin
        presence = PresenceChannel.new("/chat-reply/#{message.chat_channel_id}")
        presence.present(user_id: bot_user_id, client_id: "12345")
      rescue StandardError
        # ignore issues with permissions related to communicating presence
      end
    end

    if create_bot_reply
      blocked_question_evaluation =
        ::DiscourseChatbot::BlockedQuestionMatcher.new.evaluate(
          opts[:message_body],
          submission: post || message,
        )

      if blocked_question_evaluation
        audit_entry = blocked_question_audit(blocked_question_evaluation)
        opts[:initial_inner_thoughts] = [audit_entry]
      end

      if blocked_question_evaluation&.dig(:blocked)
        reply_and_thoughts[:reply] = if blocked_question_evaluation[:strategy] == "system_one"
          I18n.t("chatbot.errors.out_of_scope_question")
        else
          I18n.t(
            "chatbot.errors.blocked_question",
            category: blocked_question_evaluation[:category],
          )
        end
        reply_and_thoughts[:inner_thoughts] = opts[:initial_inner_thoughts]
        opts[:blocked_question] = true
        create_bot_reply = false
        ::DiscourseChatbot.progress_debug_message(
          "4. Declining a question: #{blocked_question_evaluation[:outcome]}",
        )
      end
    end

    if create_bot_reply
      ::DiscourseChatbot.progress_debug_message("4. Retrieving new reply message...")
      begin
        bot = ::DiscourseChatbot::Bot.new(opts)
        reply_and_thoughts = bot.ask(opts)
      rescue ::DiscourseChatbot::Bot::NonRetryableError => e
        Rails.logger.warn("Chatbot: Reply stopped without retrying: #{e}")
        error_key =
          if e.is_a?(::DiscourseChatbot::Bot::TokenBudgetError)
            "chatbot.errors.token_budget"
          else
            "chatbot.errors.chain_limit"
          end
        reply_and_thoughts[:reply] = I18n.t(error_key)
        reply_and_thoughts[:inner_thoughts] = bot.inner_thoughts if bot.respond_to?(:inner_thoughts)
        if bot.respond_to?(:usage_statistics)
          reply_and_thoughts[:usage_statistics] = bot.usage_statistics
        end
      rescue => e
        if non_retryable_provider_error?(e) ||
             (bot.respond_to?(:remote_lookup_attempted?) && bot.remote_lookup_attempted?)
          Rails.logger.error("Chatbot: Reply stopped without retrying (#{e.class})")
          reply_and_thoughts[:reply] = I18n.t("chatbot.errors.provider_request")
          reply_and_thoughts[:inner_thoughts] = bot.inner_thoughts if bot.respond_to?(
            :inner_thoughts,
          )
          if bot.respond_to?(:usage_statistics)
            reply_and_thoughts[:usage_statistics] = bot.usage_statistics
          end
        else
          Rails.logger.error("Chatbot: There was a problem, but will retry til limit: #{e}")
          fail e
        end
      end
    end
    opts.merge!(reply_and_thoughts)
    if type == ::DiscourseChatbot::POST
      reply_creator = ::DiscourseChatbot::Post::PostReplyCreator.new(opts)
    else
      reply_creator = ::DiscourseChatbot::Message::MessageReplyCreator.new(opts)
    end
    reply_creator.create
  end

  private

  def non_retryable_provider_error?(error)
    return false if !error.respond_to?(:response) || !error.response.is_a?(Hash)

    status = (error.response[:status] || error.response["status"]).to_i
    status.between?(400, 499) && !TRANSIENT_PROVIDER_HTTP_STATUSES.include?(status)
  end

  def blocked_question_audit(evaluation)
    details = {
      **evaluation.slice(
        :provider,
        :duration_ms,
        :request_count,
        :question_count,
        :request_bytes,
        :decision_fallback,
        :status,
      ),
      strategy: evaluation[:strategy],
      model: evaluation[:model],
      decision: evaluation[:decision],
      reason: evaluation[:reason],
      probabilities: evaluation[:probabilities],
      probability: evaluation[:probability],
      confidence: evaluation[:confidence],
      usage: evaluation[:usage],
      system_one_fallback: evaluation[:system_one_fallback],
      category: evaluation[:category],
      example_question: evaluation[:question],
      similarity: evaluation[:similarity]&.round(4),
      threshold: evaluation[:threshold],
      embedding_model: evaluation[:embedding_model],
      error: evaluation[:error],
    }.compact

    {
      type: "blocked_question_evaluation",
      outcome: evaluation[:outcome],
      content:
        I18n.t(
          "chatbot.inner_thoughts.blocked_question_evaluation.#{evaluation[:outcome]}",
          **details,
          explanation:
            evaluation[:reason] &&
              I18n.t("chatbot.inner_thoughts.system_one_reasons.#{evaluation[:reason]}"),
        ),
      **details,
    }
  end
end
