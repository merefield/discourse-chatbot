# frozen_string_literal: true

module DiscourseChatbot
  class SystemOneClient < DecisionClient::Adapter
    def self.configured?
      SiteSetting.chatbot_decision_provider == "jev" &&
        [
          SiteSetting.chatbot_system_one_model,
          SiteSetting.chatbot_system_one_url,
          SiteSetting.chatbot_system_one_key,
        ].all?(&:present?)
    end

    private

    def provider
      "jev"
    end

    def model
      SiteSetting.chatbot_system_one_model.strip
    end

    def endpoint
      SiteSetting.chatbot_system_one_url.strip
    end

    def key
      SiteSetting.chatbot_system_one_key.strip
    end

    def payload(state, questions)
      { model: model, state: state, questions: questions }
    end

    def normalize(answers)
      answers
    end
  end
end
