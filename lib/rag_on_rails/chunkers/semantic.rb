# frozen_string_literal: true

module RagOnRails
  module Chunkers
    # Embeds every sentence and starts a new chunk where the topic shifts most.
    # Better boundaries on long mixed text, but one embedding per sentence.
    class Semantic
      def initialize(settings, embedder: nil)
        @max = settings[:max_chars]
        @min = settings[:min_chars]
        @percentile = settings[:breakpoint_percentile]
        @embedder = embedder
      end

      def signature = ["semantic", @max, @min, @percentile]

      def call(text)
        units = Splitter.sentences(text).flat_map { |span| Splitter.hard_split(text, span, @max) }
        return Splitter.pack(text, units, @max) if units.size < 3 || text.length <= @min

        vectors = (@embedder || RagOnRails.embedder).embed_documents(units.map { |from, to| text[from...to] })
        distances = vectors.each_cons(2).map { |a, b| 1 - cosine(a, b) }
        threshold = percentile(distances)

        groups = [[units.first]]
        units.drop(1).each_with_index do |unit, index|
          start = groups.last.first[0]
          topic_shift = distances[index] > threshold && groups.last.last[1] - start >= @min
          topic_shift || unit[1] - start > @max ? groups << [unit] : groups.last << unit
        end
        groups.map { |group| text[group.first[0]...group.last[1]].strip }
      end

      private

      def cosine(a, b)
        dot = norm_a = norm_b = 0.0
        a.each_with_index { |x, i| dot += x * b[i]; norm_a += x * x; norm_b += b[i] * b[i] }
        norm_a.zero? || norm_b.zero? ? 0.0 : dot / Math.sqrt(norm_a * norm_b)
      end

      def percentile(values)
        sorted = values.sort
        position = (sorted.size - 1) * @percentile / 100.0
        low = sorted[position.floor]
        low + (sorted[position.ceil] - low) * (position - position.floor)
      end
    end
  end
end
