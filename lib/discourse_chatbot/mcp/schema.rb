# frozen_string_literal: true

require "json_schemer"

module DiscourseChatbot
  module Mcp
    class Schema
      TYPES = %w[string number integer boolean array object null].freeze
      CONSTRAINTS = %w[
        type
        enum
        const
        minLength
        maxLength
        minimum
        maximum
        exclusiveMinimum
        exclusiveMaximum
        multipleOf
        minItems
        maxItems
        uniqueItems
        minProperties
        maxProperties
        pattern
        format
      ].freeze
      DECORATIONS = %w[
        title
        description
        default
        examples
        deprecated
        readOnly
        writeOnly
        $comment
      ].freeze

      attr_reader :projection

      def self.valid_output?(schema, data)
        return true unless schema
        validator = new(schema, schema.fetch("properties", {}).keys, {}, output: true)
        validator.valid_document?(data)
      rescue Error, NoMethodError, TypeError
        false
      end

      def self.well_formed?(schema)
        schema.is_a?(Hash) && JSONSchemer.draft202012.valid?(schema)
      rescue StandardError
        false
      end

      def initialize(original, exposed, fixed, output: false)
        @output = output
        @original = original
        @nodes = 0
        @full = expand(original)
        properties = @full.fetch("properties", {})
        required = @full.fetch("required", [])
        unless exposed.is_a?(Array) && exposed.uniq == exposed && fixed.is_a?(Hash) &&
                 (exposed & fixed.keys).empty? && (exposed + fixed.keys - properties.keys).empty? &&
                 (required - exposed - fixed.keys).empty?
          raise Error, :input_fields
        end
        @fixed = fixed
        fixed.each do |key, value|
          raise Error, :invalid_fixed unless valid?(properties.fetch(key), value)
        end
        @projection = {
          "type" => "object",
          "properties" => properties.slice(*exposed),
          "required" => required & exposed,
          "additionalProperties" => false,
        }
      rescue KeyError, TypeError, NoMethodError, JSON::JSONError
        raise Error.new(:unsupported_schema), cause: nil
      end

      def arguments(input)
        unless input.is_a?(Hash) && JSON.generate(input, max_nesting: 16).bytesize <= 16_384 &&
                 valid?(@projection, input)
          raise Error, :invalid_arguments
        end
        complete = input.merge(@fixed)
        raise Error, :invalid_arguments unless valid_document?(complete)
        complete
      rescue JSON::JSONError
        raise Error.new(:invalid_arguments), cause: nil
      end

      def valid_document?(data)
        valid?(@full, data)
      end

      private

      def valid?(schema, value)
        Timeout.timeout(0.25) { JSONSchemer.schema(schema, format: false).valid?(value) }
      rescue StandardError
        false
      end

      # Flatten only bounded local references. No network resolution, descriptions or examples.
      def expand(node, depth = 0)
        @nodes += 1
        raise Error, :unsupported_schema unless node.is_a?(Hash) && depth <= 10 && @nodes <= 256
        if node.key?("$ref")
          path = node["$ref"].to_s
          unless path.match?(%r{\A#/(?:\$defs|definitions)/[^/]+\z}) &&
                   (node.keys - DECORATIONS - ["$ref"]).empty?
            raise Error, :unsupported_schema
          end
          section, name = path.delete_prefix("#/").split("/")
          return expand(@original.dig(section, name.gsub("~1", "/").gsub("~0", "~")), depth + 1)
        end
        keys =
          node.keys - CONSTRAINTS - DECORATIONS -
            %w[$schema $defs definitions properties required additionalProperties items oneOf anyOf]
        raise Error, :unsupported_schema if keys.any? || node.key?("x-mcp-header")
        output = node.slice(*CONSTRAINTS)
        types = Array(node["type"])
        if (types - TYPES).any? || (types.empty? && (node.keys & %w[enum const oneOf anyOf]).empty?)
          raise Error, :unsupported_schema
        end
        %w[oneOf anyOf].each do |key|
          next unless node.key?(key)
          if depth.zero? || !node[key].is_a?(Array) || node[key].empty?
            raise Error, :unsupported_schema
          end
          output[key] = node[key].map { |child| expand(child, depth + 1) }
        end
        if types.include?("object")
          fields = node.fetch("properties", {})
          raise Error, :unsupported_schema unless fields.is_a?(Hash)
          output["properties"] = fields.transform_values { |child| expand(child, depth + 1) }
          output["required"] = node.fetch("required", [])
          unless output["required"].is_a?(Array) && (output["required"] - fields.keys).empty? &&
                   [true, false].include?(node.fetch("additionalProperties", false))
            raise Error, :unsupported_schema
          end
          output["additionalProperties"] = @output && node.fetch("additionalProperties", true)
        end
        output["items"] = expand(node.fetch("items"), depth + 1) if types.include?("array")
        raise Error, :unsupported_schema if depth.zero? && !JSONSchemer.valid_schema?(output)
        output
      end
    end
  end
end
