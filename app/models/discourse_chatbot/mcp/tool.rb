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
        raise Error, :invalid_catalogue unless entry.is_a?(Hash)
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
    end
  end
end
