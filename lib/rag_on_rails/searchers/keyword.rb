# frozen_string_literal: true

module RagOnRails
  module Searchers
    # Finds chunks that share words with the question, using Postgres full-text search.
    class Keyword
      # Hyphens etc. become spaces, here and in the migration, so that a code
      # like E-4012 is found whichever way it is written.
      SEPARATORS = "-_/"

      def initialize(chunks, question, language:)
        @chunks = chunks
        @question = question
        @language = language
      end

      # Returns [[chunk, score], ...], best first.
      def call(limit)
        rank = "ts_rank(rag_chunks.searchable, #{tsquery}, 1)"
        @chunks.select(Chunk.search_columns, "#{rank} AS keyword_score")
               .where("rag_chunks.searchable @@ #{tsquery}")
               .order(Arel.sql("#{rank} DESC, rag_chunks.id"))
               .limit(limit)
               .map { |chunk| [chunk, chunk["keyword_score"].to_f] }
      end

      private

      # Any word may match. Requiring all of them would fail on most real
      # questions; ranking favours the chunks that match more.
      def tsquery
        @tsquery ||= begin
          connection = Chunk.connection
          text = connection.quote(@question.tr(SEPARATORS, " "))
          # Only the operators, which have spaces around them: a word can hold an & too ('a&b=c' in a URL).
          "replace(plainto_tsquery(#{connection.quote(@language)}::regconfig, #{text})::text, ' & ', ' | ')::tsquery"
        end
      end
    end
  end
end
