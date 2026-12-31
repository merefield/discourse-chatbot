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

# == Schema Information
#
# Table name: chatbot_mcp_events
#
#  id         :bigint           not null, primary key
#  action     :string           not null
#  details    :jsonb            not null
#  created_at :datetime         not null
#  admin_id   :integer
#
# Indexes
#
#  index_chatbot_mcp_events_on_created_at  (created_at)
#
