# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class Error < BoundedHttp::Error
    end

    def self.now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def self.canonical(value)
      case value
      when Hash
        value.sort.to_h.transform_values { |item| canonical(item) }
      when Array
        value.map { |item| canonical(item) }
      else
        value
      end
    end

    def self.active?
      SiteSetting.chatbot_enabled && SiteSetting.chatbot_mcp_enabled
    end

    def self.binary_text?(text)
      text.match?(%r{data:[^\s,]*;base64,|[A-Za-z0-9+/]{512,}={0,2}}i)
    end
  end
end
