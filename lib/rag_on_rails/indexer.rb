# frozen_string_literal: true

require "digest"

module RagOnRails
  # Splits, embeds and stores the askable columns of one record.
  class Indexer
    def self.chunks_for(model, id) = Chunk.where(record_type: model.base_class.name, record_id: id.to_s)

    def initialize(record)
      @record = record
      @model = record.class
    end

    # Returns the number of columns that were (re)indexed. Unchanged text is skipped.
    def call(force: false)
      Setup.verify!(@model)
      stored = chunks.distinct.pluck(:column_name, :digest).group_by(&:first).transform_values { |rows| rows.map(&:last) }
      chunks.where.not(column_name: @model.askable_columns.map(&:to_s)).delete_all

      @model.askable_columns.count do |column|
        digest = digest_for(@record, column)
        next false if !force && (stored[column.to_s] == [digest] || (stored[column.to_s].nil? && text_of(@record, column).blank?))

        store(column, digest, build_rows(column, digest))
      end
    end

    private

    def chunks = self.class.chunks_for(@model, @record.id)
    def text_of(record, column) = record.public_send(column).to_s
    def context_of(record) = record.askable_context.to_s

    def digest_for(record, column)
      Digest::SHA256.hexdigest([text_of(record, column), context_of(record),
                                RagOnRails.embedder.signature, RagOnRails.chunker.signature].to_json)
    end

    def build_rows(column, digest)
      text = text_of(@record, column)
      return [] if text.blank?

      context = context_of(@record).presence
      passages = RagOnRails.chunker.call(text)
      vectors = RagOnRails.embedder.embed_documents(passages.map { |passage| Chunk.text_for(context, passage) })
      now = Time.current
      passages.zip(vectors).each_with_index.map do |(passage, vector), position|
        { record_type: @model.base_class.name, record_id: @record.id.to_s, column_name: column.to_s, position: position,
          content: passage, context: context, digest: digest, embedding_model: RagOnRails.embedder.model,
          embedding: vector, created_at: now, updated_at: now }
      end
    end

    # Embedding is slow, so it happens before the lock. If the record changed in
    # the meantime, leave it: that change queued its own job.
    def store(column, digest, rows)
      @model.transaction do
        current = @model.unscoped.lock.find_by(@model.primary_key => @record.id)
        next false if current.nil? || digest_for(current, column) != digest

        chunks.where(column_name: column.to_s).delete_all
        Chunk.insert_all!(rows) if rows.any?
        true
      end
    end
  end
end
