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

      def self.snapshot(entry)
        raise Error, :invalid_catalogue unless entry.is_a?(Hash)
        name = entry["name"]
        input = entry["inputSchema"]
        output = entry["outputSchema"]
        annotations = entry.fetch("annotations", {})
        raise Error, :invalid_catalogue if output && !output.is_a?(Hash)
        if entry.key?("description") && !entry["description"].is_a?(String)
          raise Error, :invalid_catalogue
        end
        unless name.is_a?(String) && name.match?(/\A[a-zA-Z0-9_.-]{1,128}\z/) &&
                 input.is_a?(Hash) && input["type"] == "object" && annotations.is_a?(Hash)
          raise Error, :invalid_catalogue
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
