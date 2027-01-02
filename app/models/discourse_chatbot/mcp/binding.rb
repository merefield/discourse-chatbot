# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class Binding < ActiveRecord::Base
      self.table_name = "chatbot_mcp_bindings"

      belongs_to :tool, class_name: "DiscourseChatbot::Mcp::Tool"
      has_many :policies,
               class_name: "DiscourseChatbot::Mcp::Policy",
               dependent: :restrict_with_error
      delegate :server, to: :tool

      validates :local_name,
                format: {
                  with: /\A[a-zA-Z_][a-zA-Z0-9_-]{0,63}\z/,
                },
                uniqueness: {
                  case_sensitive: false,
                }
      validates :purpose, presence: true, length: { maximum: 512 }
      validates :keywords, length: { maximum: 255 }
      validates :priority, numericality: { only_integer: true, in: -1000..1000 }
      validates :max_results, numericality: { only_integer: true, in: 1..20 }
      validates :max_result_tokens, numericality: { only_integer: true, in: 64..8000 }
      validates :max_calls, numericality: { only_integer: true, in: 1..16 }

      validate :check_configuration

      def approve!(fingerprint)
        unless tool.reviewable? && fingerprint.present? && fingerprint == tool.fingerprint
          raise Error, :review_required
        end
        self.approved_fingerprint = fingerprint
      end

      def approved?
        tool.reviewable? && approved_fingerprint == tool.fingerprint
      end

      def citation_mapping?
        result_mapping["text"].present? && result_mapping["url"].present?
      end

      def schema
        Schema.new(tool.input_schema, exposed_inputs, fixed_arguments)
      end

      def definition
        { "name" => local_name, "description" => purpose, "parameters" => schema.projection }
      end

      def self.reserved_names
        names = DiscourseChatbot::Tool::BUILT_IN_TOOL_NAMES.dup
        DiscourseChatbot::Tool.descendants.each do |klass|
          next if Bot::BUILT_IN_TOOL_CLASSES.include?(klass.to_s)
          names << klass.new.name
        rescue StandardError
          next
        end
        UserField
          .pluck(:name)
          .each do |name|
            names << I18n.t(
              "chatbot.prompt.function.user_information.name",
              user_field: name.downcase.tr(" ", "_"),
            )
          end
        names
      end

      private

      def check_configuration
        if self.class.reserved_names.any? { |reserved| reserved.casecmp?(local_name.to_s) }
          raise Error, :name_collision
        end
        if persisted? && (will_save_change_to_local_name? || will_save_change_to_tool_id?)
          raise Error, :immutable_alias
        end
        if !bands.is_a?(Array) || (bands - TRUST_LEVELS).any? ||
             [group_ids, category_ids, channel_ids].any? { |ids|
               !ids.is_a?(Array) || !ids.all? { |id| id.is_a?(Integer) && id.positive? }
             }
          raise Error, :invalid_audience
        end
        if enabled &&
             (
               bands.empty? ||
                 (category_ids.empty? && channel_ids.empty? && !allow_pm && !allow_dm) ||
                 (!public_data && (group_ids.empty? || allow_pm || allow_dm))
             )
          raise Error, :invalid_audience
        end
        raise Error, :review_required if enabled && !approved?
        if allow_prefetch &&
             (
               !exposed_inputs.is_a?(Array) || exposed_inputs.size != 1 ||
                 definition.dig("parameters", "properties", exposed_inputs.first, "type") !=
                   "string"
             )
          raise Error, :invalid_prefetch
        end
        raise Error, :invalid_mapping unless Formatter.valid_mapping?(result_mapping)
        if persisted? && !citation_mapping? && policies.exists?(mode: "strict")
          raise Error, :invalid_mapping
        end
        if fixed_arguments.to_json.bytesize > 16_384 ||
             Budget.definition_cost(definition) > SiteSetting.chatbot_mcp_definition_tokens
          raise Error, :definition_limit
        end
      end
    end
  end
end

# == Schema Information
#
# Table name: chatbot_mcp_bindings
#
#  id                   :bigint           not null, primary key
#  allow_dm             :boolean          default(FALSE), not null
#  allow_pm             :boolean          default(FALSE), not null
#  allow_prefetch       :boolean          default(FALSE), not null
#  approved_fingerprint :string
#  bands                :jsonb            not null
#  category_ids         :jsonb            not null
#  channel_ids          :jsonb            not null
#  enabled              :boolean          default(FALSE), not null
#  exposed_inputs       :jsonb            not null
#  fixed_arguments      :jsonb            not null
#  group_ids            :jsonb            not null
#  keywords             :string           default(""), not null
#  local_name           :string           not null
#  max_calls            :integer          default(3), not null
#  max_result_tokens    :integer          default(1500), not null
#  max_results          :integer          default(4), not null
#  priority             :integer          default(0), not null
#  public_data          :boolean          default(FALSE), not null
#  purpose              :string(512)      not null
#  result_mapping       :jsonb            not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  tool_id              :bigint           not null
#
# Indexes
#
#  idx_chatbot_mcp_binding_name           (lower((local_name)::text)) UNIQUE
#  index_chatbot_mcp_bindings_on_tool_id  (tool_id)
#
