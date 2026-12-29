# frozen_string_literal: true

module RagOnRails
  # One searchable passage of one column of one record.
  class Chunk < ActiveRecord::Base
    self.table_name = "rag_chunks"

    SEARCH_COLUMNS = %i[id record_type record_id column_name position content context embedding_model].freeze
    # Installs from 0.1.0 do not have these. They are only needed for attached files.
    FILE_COLUMNS = %w[attachment_id filename location].freeze

    has_neighbors :embedding

    def self.file_columns? = (FILE_COLUMNS - column_names).empty?
    def self.search_columns = file_columns? ? SEARCH_COLUMNS + FILE_COLUMNS.map(&:to_sym) : SEARCH_COLUMNS

    # The text given to the embedding model, the reranker and the reasoner.
    def self.text_for(context, content) = [context.presence, content].compact.join("\n")

    def text = self.class.text_for(context, content)
  end
end
