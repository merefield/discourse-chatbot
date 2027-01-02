# frozen_string_literal: true

require "json_schemer"

module DiscourseChatbot
  module Mcp
    class Schema
      TYPES = %w[string number integer boolean array object null].freeze
      ALTERNATIVES = %w[oneOf anyOf].freeze
      OBJECT_KEYS = %w[properties required additionalProperties].freeze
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
          field = properties.fetch(key)
          raise Error, :invalid_fixed unless valid?(field, value)
          projected = project_input(field)
          raise Error, :invalid_fixed if projected != field && !valid?(projected, value)
        end
        inputs = properties.slice(*exposed)
        inputs.transform_values! { |field| project_input(field) } unless output
        @projection = {
          "type" => "object",
          "properties" => inputs,
          "required" => required & exposed,
          "additionalProperties" => false,
        }
        project_object_constraints unless output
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

      def project_object_constraints
        exposed = @projection["properties"].keys
        minimum = @full.fetch("minProperties", 0) - @fixed.size
        maximum = @full.fetch("maxProperties", exposed.size + @fixed.size) - @fixed.size
        required = @projection["required"].size
        raise Error, :input_fields if [minimum, required].max > [maximum, exposed.size].min
        @projection["minProperties"] = minimum if minimum > required
        @projection["maxProperties"] = maximum if maximum < exposed.size

        # Whole-object constraints may include pins and values of unexposed fields.
        return unless @full.key?("enum") || @full.key?("const")
        choices = @full["enum"]
        if @full.key?("const")
          raise Error, :input_fields if choices && !choices.include?(@full["const"])
          choices = [@full["const"]]
        end
        allowed =
          choices.filter_map do |object|
            next unless object.is_a?(Hash) && object.except(*exposed) == @fixed
            object.slice(*exposed)
          end
        raise Error, :input_fields if allowed.empty?
        @projection["enum"] = allowed
      end

      def valid?(schema, value)
        Timeout.timeout(0.25) { JSONSchemer.schema(schema, format: false).valid?(value) }
      rescue StandardError
        false
      end

      # Flatten only bounded local references. No network resolution, descriptions or examples.
      def expand(node, depth = 0, branch: false)
        @nodes += 1
        raise Error, :unsupported_schema unless node.is_a?(Hash) && depth <= 10 && @nodes <= 256
        if node.key?("$ref")
          path = node["$ref"].to_s
          unless path.match?(%r{\A#/(?:\$defs|definitions)/[^/]+\z}) &&
                   (node.keys - DECORATIONS - ["$ref"]).empty?
            raise Error, :unsupported_schema
          end
          section, name = path.delete_prefix("#/").split("/")
          target = @original.dig(section, name.gsub("~1", "/").gsub("~0", "~"))
          return expand(target, depth + 1, branch: branch)
        end
        keys = node.keys
        unsupported =
          keys - CONSTRAINTS - DECORATIONS - ALTERNATIVES - OBJECT_KEYS -
            %w[$schema $defs definitions items]
        raise Error, :unsupported_schema if unsupported.any? || node.key?("x-mcp-header")
        types = Array(node["type"])
        alternatives = ALTERNATIVES & keys
        object = types.include?("object") || keys.intersect?(OBJECT_KEYS)
        constrained =
          types.any? || alternatives.any? || keys.intersect?(%w[enum const]) || (branch && object)
        raise Error, :unsupported_schema if !constrained || (types - TYPES).any?

        output = node.slice(*CONSTRAINTS)
        alternatives.each do |key|
          if depth.zero? || !node[key].is_a?(Array) || node[key].empty?
            raise Error, :unsupported_schema
          end
          output[key] = node[key].map { |child| expand(child, depth + 1, branch: true) }
        end
        if object
          output.merge!(object_constraints(node, depth, shared: branch || alternatives.any?))
        end
        if types.include?("array") || node.key?("items")
          output["items"] = expand(node.fetch("items"), depth + 1)
        end
        raise Error, :unsupported_schema if depth.zero? && !JSONSchemer.valid_schema?(output)
        output
      end

      def object_constraints(node, depth, shared:)
        fields = node.fetch("properties", {})
        required = node.fetch("required", [])
        additional = node.fetch("additionalProperties", true)
        unless fields.is_a?(Hash) && required.is_a?(Array) && [true, false].include?(additional)
          raise Error, :unsupported_schema
        end
        raise Error, :unsupported_schema if !shared && (required - fields.keys).any?
        constraints = {
          "properties" => fields.transform_values { |child| expand(child, depth + 1) },
          "required" => required,
        }
        constraints["additionalProperties"] = false unless additional
        constraints
      end

      # Closing a child object can change which oneOf branches match. Keep the expanded
      # server schema intact for the independent check after fixed arguments are merged.
      def project_input(schema, branch: false)
        input = schema.dup
        if schema.key?("properties")
          input["properties"] = schema["properties"].transform_values do |field|
            project_input(field)
          end
        end
        input["items"] = project_input(schema["items"]) if schema.key?("items")
        alternatives = ALTERNATIVES & schema.keys
        alternatives.each do |key|
          input[key] = schema[key].map { |child| project_input(child, branch: true) }
        end
        unless branch || schema.key?("additionalProperties")
          if alternatives.any? && object_fields?(schema)
            input["unevaluatedProperties"] = false
          elsif schema.key?("properties")
            input["additionalProperties"] = false
          end
        end
        input
      end

      def object_fields?(schema)
        schema.key?("properties") ||
          ALTERNATIVES.any? { |key| schema[key]&.any? { |child| object_fields?(child) } }
      end
    end
  end
end
