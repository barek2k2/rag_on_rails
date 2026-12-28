# frozen_string_literal: true

module RagOnRails
  module Searchers
    # Finds chunks with a similar meaning.
    class Vector
      def initialize(chunks, query_vector, min_similarity:)
        @chunks = chunks
        @query_vector = query_vector
        @min_similarity = min_similarity
      end

      # Returns [[chunk, cosine similarity], ...], best first.
      def call(limit)
        @chunks.select(Chunk::SEARCH_COLUMNS)
               .nearest_neighbors(:embedding, @query_vector, distance: "cosine")
               .limit(limit)
               .map { |chunk| [chunk, 1 - chunk.neighbor_distance.to_f] }
               .select { |_, similarity| similarity >= @min_similarity }
      end
    end
  end
end
