# frozen_string_literal: true

module RagOnRails
  module Chunkers
    # Packs whole paragraphs together up to max_chars. Splits by sentence only
    # when a single paragraph is too long.
    class Paragraph
      def initialize(settings)
        @max = settings[:max_chars]
      end

      def signature = ["paragraph", @max]

      def call(text)
        units = Splitter.paragraphs(text).flat_map do |from, to|
          next [[from, to]] if to - from <= @max

          Splitter.sentences(text[from...to]).flat_map { |a, b| Splitter.hard_split(text, [from + a, from + b], @max) }
        end
        Splitter.pack(text, units, @max)
      end
    end
  end
end
