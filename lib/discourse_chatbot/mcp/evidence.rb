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
        return false if urls.empty? || (urls - @passages.keys).any?
        # A substring can reverse the meaning of a sentence by dropping a qualification.
        claims = sentences(urls.uniq.reduce(answer) { |text, url| text.gsub(url, "") })
        cited = @passages.values_at(*urls.uniq)
        cited.all? { |passages| (claims & passages).any? } && (claims - cited.flatten).empty?
      end

      private

      def sentences(text)
        text.split(/(?<=[.!?。！？])\s+|\n+/).map(&:squish).reject(&:blank?)
      end
    end
  end
end
