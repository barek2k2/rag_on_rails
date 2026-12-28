# frozen_string_literal: true

module RagOnRails
  # One searchable passage of one column of one record.
  class Chunk < ActiveRecord::Base
    self.table_name = "rag_chunks"

    SEARCH_COLUMNS = %i[id record_type record_id column_name position content context embedding_model].freeze

    has_neighbors :embedding

    # The text given to the embedding model, the reranker and the reasoner.
    def self.text_for(context, content) = [context.presence, content].compact.join("\n")

    def text = self.class.text_for(context, content)
  end
end
