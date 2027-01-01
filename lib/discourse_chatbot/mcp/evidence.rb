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
        can
        could
        do
        does
        for
        from
        how
        i
        in
        is
        it
        long
        many
        much
        my
        of
        on
        or
        should
        the
        to
        what
        when
        where
        which
        why
        will
        with
        would
        you
        your
      ].freeze

      def self.words(text)
        text.downcase.scan(/[[:alnum:]]+/).uniq - STOP
      end

      def initialize(query, rows)
        @terms = self.class.words(query)
        @passages = {}
        return if @terms.empty?

        rows.each do |row|
          next if row[:url].blank?
          phrases = sentences(row[:text])
          phrases.pop if row[:truncated] && phrases.last&.end_with?("…")
          phrases.select! do |phrase|
            (@terms & self.class.words(phrase)).size >= [2, @terms.size].min
          end
          (@passages[row[:url]] ||= []).concat(phrases) if phrases.any?
        end
      end

      def relevant?
        @passages.any?
      end

      def supports?(answer, urls)
        return false if urls.empty?

        remaining = answer.squish
        urls.each do |url|
          passages = @passages[url]
          return false unless passages

          quote, citation, remaining = remaining.partition(" #{url}")
          return false if citation.empty? || remaining.match?(/\A\S/)

          claims = sentences(quote)
          return false if claims.empty? || (claims - passages).any?
        end
        remaining.empty?
      end

      private

      def sentences(text)
        # A line wrap can separate a qualification from the rest of its sentence.
        text.squish.split(/(?<=[.!?。！？]) /)
      end
    end
  end
end
