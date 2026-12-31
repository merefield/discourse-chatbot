# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class Formatter
      Result =
        Struct.new(:content, :rows, :dropped, :truncated, keyword_init: true) do
          def sources
            rows.pluck(:url).compact.uniq
          end

          def summary
            {
              results: rows.size,
              dropped: dropped,
              tokens: Budget.tokens(content),
              truncated: truncated,
            }
          end
        end

      def self.valid_mapping?(mapping)
        unless mapping.is_a?(Hash) && (mapping.keys - %w[collection title text url fallback]).empty?
          return false
        end
        return false if mapping.any? && mapping["text"].blank?
        return false if [true, false].exclude?(mapping.fetch("fallback", false))
        mapping
          .except("fallback")
          .values
          .all? do |path|
            path.is_a?(String) &&
              path.match?(/\A(?:\$|[[:alnum:]_-]{1,80}(?:\.[[:alnum:]_-]{1,80}){0,7})\z/)
          end
      end

      def initialize(binding, tokens:, strict: false)
        @mapping = binding.result_mapping
        @output_schema = binding.tool.output_schema
        @strict = strict
        @max_results = [binding.max_results, SiteSetting.chatbot_mcp_result_count].min
        @tokens = tokens
      end

      def format(result)
        rows = mapped_rows(result)
        raise Error, :empty if rows.empty?
        kept = []
        seen = Set.new
        truncated = false
        rows.each do |row|
          break if kept.size >= @max_results
          text = field(row, @mapping.fetch("text", "$"))
          next unless text.is_a?(String) && text.present? && !binary?(text)
          text = text.strip
          next if seen.include?(text)
          url = source(field(row, @mapping["url"]))
          next if @strict && !url
          title = field(row, @mapping["title"])
          entry = {
            text: text,
            title: title.is_a?(String) ? title.strip.first(200).presence : nil,
            url: url,
          }.compact
          if !fits?(kept + [entry], rows.size)
            break if kept.any?
            entry = shorten(entry, rows.size)
            raise Error, :evidence_limit unless entry
            truncated = true
          end
          seen << text
          kept << entry
        end
        raise Error, :invalid_mapping if kept.empty?
        Result.new(
          content: render(kept, rows.size),
          rows: kept,
          dropped: rows.size - kept.size,
          truncated: truncated || kept.size < rows.size,
        )
      end

      private

      def mapped_rows(result)
        structured = result["structuredContent"]
        if structured.is_a?(Hash) && Schema.valid_output?(@output_schema, structured)
          rows = unpack(structured)
          if rows &&
               (
                 rows.empty? ||
                   rows.any? { |row| field(row, @mapping.fetch("text", "$")).is_a?(String) }
               )
            return rows
          end
        end
        blocks =
          Array(result["content"]).filter_map do |block|
            next unless block.is_a?(Hash) && block["type"] == "text" && block["text"].is_a?(String)
            block["text"].strip.presence
          end
        if blocks.empty?
          raise Error, :invalid_mapping if structured
          raise Error, :unsupported_content if result["content"].present?
          return []
        end
        rows =
          blocks.flat_map do |text|
            value =
              begin
                JSON.parse(text, max_nesting: 32) if text.start_with?("{", "[")
              rescue JSON::ParserError
                nil
              end
            entries = unpack(value || text)
            if entries.nil? ||
                 (
                   entries.any? &&
                     entries.none? { |row| field(row, @mapping.fetch("text", "$")).is_a?(String) }
                 )
              raise Error, :invalid_mapping unless @mapping["fallback"] && !@strict
              @plain_fallback = true
              break blocks
            end
            entries
          end
        @mapping = {} if @plain_fallback
        rows
      end

      def unpack(value)
        collection = field(value, @mapping.fetch("collection", "$"))
        return if collection.nil?
        collection.is_a?(Array) ? collection : [collection]
      end

      def field(row, path)
        return if path.blank?
        return row if path == "$"
        path
          .split(".")
          .reduce(row) do |node, key|
            if node.is_a?(Hash)
              node[key]
            elsif node.is_a?(Array) && key.match?(/\A\d{1,5}\z/)
              node[key.to_i]
            end
          end
      end

      def binary?(text)
        text.match?(%r{data:[^\s,]*;base64,|[A-Za-z0-9+/]{512,}={0,2}}i)
      end

      def source(value)
        return unless value.is_a?(String) && value.bytesize <= 2048
        uri = URI.parse(value)
        return unless uri.is_a?(URI::HTTPS) && uri.host.present? && !uri.userinfo && uri.port == 443
        # Forum provenance belongs to the local search tool with its own post visibility checks.
        return if uri.host.casecmp?(Discourse.current_hostname)
        uri.normalize.to_s
      rescue URI::Error
        nil
      end

      def render(entries, total)
        payload = { passages: entries }
        payload[:omitted] = total - entries.size if entries.size < total
        JSON.generate(payload)
      end

      def fits?(entries, total)
        Budget.tokens(render(entries, total)) <= @tokens
      end

      def shorten(entry, total)
        text = entry[:text]
        maximum = [text.length, @tokens * 2].min
        length =
          (0..maximum).bsearch do |size|
            !fits?([entry.merge(text: text.first(size) + "…", truncated: true)], total)
          end
        size = (length || maximum + 1) - 1
        return if size < 16
        excerpt = text.first(size)
        boundary = excerpt.rindex(/\s/)
        excerpt = excerpt.first(boundary) if boundary && boundary > size / 2
        entry.merge(text: excerpt.rstrip + "…", truncated: true)
      end
    end
  end
end
