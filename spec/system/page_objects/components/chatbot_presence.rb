# frozen_string_literal: true

module PageObjects
  module Components
    class ChatbotPresence < PageObjects::Components::Base
      def has_replying_user?(user)
        page.has_css?("#reply-control .presence-avatars [data-user-card='#{user.username}']")
      end
    end
  end
end
