# frozen_string_literal: true

require "enum_site_setting"

module DiscourseChatbot
  class DecisionProviderSiteSetting < ::EnumSiteSetting
    PROVIDERS = %w[none jev openai_decisions].freeze

    def self.values
      PROVIDERS.map { |name| { name: "chatbot.decision_provider.#{name}", value: name } }
    end

    def self.valid_value?(value)
      PROVIDERS.include?(value)
    end

    def self.translate_names?
      true
    end
  end
end
