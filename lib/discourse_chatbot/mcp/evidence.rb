# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class Evidence
      # Strict answers are deliberately extractive. This is a local overlap check,
      # not an inference about entailment or the truth of a document.
      STOP = %w[
        a
        an
        and
        are
        as
        at
        be
        by
        do
        does
        for
        from
        how
        i
        in
        is
        it
        my
        of
        on
        or
        the
        to
        what
        when
        where
        which
        why
        with
        you
        your
      ].freeze

      def self.words(text)
        text.downcase.scan(/[[:alnum:]]+/).uniq - STOP
      end

      def initialize(query, rows)
        @terms = self.class.words(query)
        @rows = rows
      end

      def relevant
        @relevant ||=
          @rows.select { |row| row[:url].present? && (@terms & self.class.words(row[:text])).any? }
      end

      def supports?(answer, urls)
        cited = relevant.select { |row| urls.include?(row[:url]) }
        return false if cited.empty? || (urls - cited.pluck(:url)).any?
        claims = urls.uniq.reduce(answer) { |text, url| text.gsub(url, "") }
        return false if (@terms & self.class.words(claims)).empty?

        # A substring can reverse the meaning of a sentence by dropping a qualification.
        passages =
          cited.flat_map do |row|
            phrases = sentences(row[:text])
            phrases.pop if row[:truncated] && phrases.last&.end_with?("…")
            phrases
          end
        (sentences(claims) - passages).empty?
      end

      private

      def sentences(text)
        text.split(/(?<=[.!?。！？])\s+|\n+/).map(&:squish).reject(&:blank?)
      end
    end
  end
end
