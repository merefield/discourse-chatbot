# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class Tool < ActiveRecord::Base
      self.table_name = "chatbot_mcp_tools"

      belongs_to :server, class_name: "DiscourseChatbot::Mcp::Server"
      has_many :bindings, class_name: "DiscourseChatbot::Mcp::Binding", dependent: :destroy

      def reviewable?
        available && annotations["readOnlyHint"] != false && !annotations["destructiveHint"]
      end

      def self.snapshot(entry, checked: {})
        raise Error, :invalid_catalogue unless entry.is_a?(Hash) && storable?(entry)
        name = entry["name"]
        input = entry["inputSchema"]
        output = entry["outputSchema"]
        annotations = entry.fetch("annotations", {})
        if entry.key?("outputSchema") && (!output.is_a?(Hash) || output["type"] != "object")
          raise Error, :invalid_catalogue
        end
        if entry.key?("description") && !entry["description"].is_a?(String)
          raise Error, :invalid_catalogue
        end
        unless name.is_a?(String) && name.match?(/\A[a-zA-Z0-9_.-]{1,128}\z/) &&
                 input.is_a?(Hash) && input["type"] == "object" && annotations.is_a?(Hash)
          raise Error, :invalid_catalogue
        end
        [input, output].compact.each do |schema|
          checked[schema] ||= Schema.well_formed?(schema)
          raise Error, :invalid_catalogue unless checked[schema]
        end
        %w[readOnlyHint destructiveHint idempotentHint openWorldHint].each do |hint|
          if annotations.key?(hint) && ![true, false].include?(annotations[hint])
            raise Error, :invalid_catalogue
          end
        end
        fields = {
          remote_name: name,
          input_schema: input,
          output_schema: output,
          annotations: annotations,
        }
        fields.merge(
          description: entry["description"].to_s.first(4000),
          fingerprint: Digest::SHA256.hexdigest(JSON.generate(Mcp.canonical(fields))),
        )
      end

      # PostgreSQL text and JSONB reject NUL even when the wire JSON is well formed.
      def self.storable?(value)
        case value
        when Hash
          value.all? { |key, item| storable?(key) && storable?(item) }
        when Array
          value.all? { |item| storable?(item) }
        when String
          !value.include?("\0")
        else
          true
        end
      end
      private_class_method :storable?
    end
  end
end

# == Schema Information
#
# Table name: chatbot_mcp_tools
#
#  id            :bigint           not null, primary key
#  annotations   :jsonb            not null
#  available     :boolean          default(TRUE), not null
#  description   :text             default(""), not null
#  fingerprint   :string           not null
#  input_schema  :jsonb            not null
#  last_seen_at  :datetime         not null
#  output_schema :jsonb
#  remote_name   :string           not null
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  server_id     :bigint           not null
#
# Indexes
#
#  index_chatbot_mcp_tools_on_server_id_and_remote_name  (server_id,remote_name) UNIQUE
#
