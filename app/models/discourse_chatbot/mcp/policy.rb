# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class Policy < ActiveRecord::Base
      self.table_name = "chatbot_mcp_policies"

      belongs_to :binding, class_name: "DiscourseChatbot::Mcp::Binding", optional: true
      validates :category_id,
                uniqueness: true,
                numericality: {
                  only_integer: true,
                  greater_than_or_equal_to: 0,
                }
      validates :mode, inclusion: { in: %w[required strict] }
      validate :check_target

      def self.for(category_id)
        where(category_id: [0, category_id].compact).order(category_id: :desc).first
      end

      def name
        binding_id ? binding&.local_name : local_name
      end

      def strict?
        mode == "strict"
      end

      def conflict?
        SiteSetting.chatbot_tool_choice_first_iteration == Bot::FORCE_LOCAL_SEARCH_TOOL &&
          name != "local_forum_search"
      end

      private

      def check_target
        raise Error, :conflict if conflict?
        if category_id && category_id.positive? && !Category.exists?(id: category_id)
          raise Error, :invalid_audience
        end
        if binding_id
          unless local_name.blank? && binding&.enabled && binding.approved?
            raise Error, :invalid_target
          end
          if strict? &&
               (!binding.result_mapping["url"].present? || !binding.result_mapping["text"].present?)
            raise Error, :invalid_mapping
          end
          if Budget.definition_cost(binding.definition) > SiteSetting.chatbot_mcp_definition_tokens
            raise Error, :definition_limit
          end
        elsif strict? || !Binding.reserved_names.include?(local_name)
          raise Error, :invalid_target
        end
      end
    end
  end
end

# == Schema Information
#
# Table name: chatbot_mcp_policies
#
#  id          :bigint           not null, primary key
#  local_name  :string
#  mode        :string           not null
#  created_at  :datetime         not null
#  updated_at  :datetime         not null
#  binding_id  :bigint
#  category_id :integer          default(0), not null
#
# Indexes
#
#  index_chatbot_mcp_policies_on_binding_id   (binding_id)
#  index_chatbot_mcp_policies_on_category_id  (category_id) UNIQUE
#
