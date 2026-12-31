# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class Event < ActiveRecord::Base
      self.table_name = "chatbot_mcp_events"

      def self.record!(actor, action, record)
        create!(
          admin_id: actor.id,
          action: action,
          details: {
            id: record.id,
            kind: record.class.name.demodulize,
          },
        )
      end
    end
  end
end
