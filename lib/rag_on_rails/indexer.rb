# frozen_string_literal: true

require "digest"

module RagOnRails
  # Splits, embeds and stores the askable columns and attached files of one record.
  class Indexer
    def self.chunks_for(model, id) = Chunk.where(record_type: model.base_class.name, record_id: id.to_s)

    # With retry_missing_files, a file that is not in storage yet raises
    # FileMissingError so a background job can retry it. Otherwise it is logged
    # and skipped: Active Storage re-indexes the record when the upload finishes.
    def initialize(record, retry_missing_files: false)
      @record = record
      @model = record.class
      @retry_missing_files = retry_missing_files
    end

    # Returns the number of columns and files that were (re)indexed. Unchanged text is skipped.
    def call(force: false)
      Setup.verify!(@model)
      sources = (@model.askable_columns + @model.askable_files).map(&:to_s)
      chunks.where.not(column_name: sources).delete_all

      index_columns(force) + @model.askable_files.sum { |name| index_files(name, force) }
    end

    private

    def chunks = self.class.chunks_for(@model, @record.id)
    def text_of(record, column) = record.public_send(column).to_s
    def context_of(record) = record.askable_context.to_s
    def signatures = [RagOnRails.embedder.signature, RagOnRails.chunker.signature]

    # --- Columns ---

    def index_columns(force)
      stored = chunks.where(column_name: @model.askable_columns.map(&:to_s)).distinct.pluck(:column_name, :digest)
                     .group_by(&:first).transform_values { |rows| rows.map(&:last) }

      @model.askable_columns.count do |column|
        digest = column_digest(@record, column)
        next false if !force && (stored[column.to_s] == [digest] || (stored[column.to_s].nil? && text_of(@record, column).blank?))

        text = text_of(@record, column)
        rows = text.blank? ? [] : build_rows([[text, context_of(@record).presence, {}]], column, digest)
        store(column, digest, rows) { |current| column_digest(current, column) }
      end
    end

    def column_digest(record, column)
      Digest::SHA256.hexdigest([text_of(record, column), context_of(record), *signatures].to_json)
    end

    # --- Attached files ---

    # Each attached file is indexed on its own, so adding one file to a record
    # with ten does not re-read the other ten. The blob checksum tells whether
    # a file changed without downloading it.
    def index_files(name, force)
      attachments = attachments_for(name)
      scope = chunks.where(column_name: name.to_s)
      scope.where.not(attachment_id: attachments.map { |attachment| attachment.id.to_s }).delete_all
      stored = scope.distinct.pluck(:attachment_id, :digest).group_by(&:first).transform_values { |rows| rows.map(&:last) }

      attachments.count do |attachment|
        digest = file_digest(@record, attachment)
        next false if !force && stored[attachment.id.to_s] == [digest]

        index_file(name, attachment, digest)
      end
    end

    def attachments_for(name)
      ActiveStorage::Attachment.where(record_type: @model.polymorphic_name, record_id: @record.id, name: name.to_s)
                               .includes(:blob).order(:id).to_a
    end

    def file_digest(record, attachment)
      blob = attachment.blob
      Digest::SHA256.hexdigest([blob.checksum, blob.filename.to_s, context_of(record), *signatures,
                                RagOnRails.extractor.signature].to_json)
    end

    def index_file(name, attachment, digest)
      sections = extract(attachment)
      return false unless sections

      context = context_of(@record).presence
      parts = sections.map do |section|
        label = [attachment.filename.to_s, section.location].compact.join(", ")
        file = { attachment_id: attachment.id.to_s, filename: attachment.filename.to_s, location: section.location }
        [section.text, [context, label].compact.join(" - "), file]
      end
      store(name, digest, build_rows(parts, name, digest), attachment: attachment) { |current| file_digest(current, attachment) }
    end

    # Returns the file's sections, or nil when it cannot be read. One unreadable
    # file is logged and skipped; it must not stop the record's other files.
    def extract(attachment)
      blob = attachment.blob
      limit = RagOnRails.config[:indexing][:max_file_mb]
      if blob.byte_size > limit * 1024 * 1024
        raise ExtractionError, "It is #{(blob.byte_size / 1024.0 / 1024).round(1)} MB, above `indexing.max_file_mb` (#{limit})."
      end

      # Download errors are left to raise, so a job retries them.
      sections = blob.open { |file| read_file(file.path, blob) }
      limit_text(sections, attachment)
    rescue ActiveStorage::FileNotFoundError
      message = "#{@model.name}##{@record.id} `#{attachment.name}` #{blob.filename} is not in storage yet."
      raise FileMissingError, "#{message} If this keeps happening, run rails \"rag:index[#{@model.name}]\"" if @retry_missing_files

      RagOnRails.logger.info("[rag_on_rails] #{message} It is indexed when its upload finishes.")
      nil
    rescue ExtractionError => e
      not_indexed(attachment, e.message)
    end

    # Readers parse untrusted files, and a malformed one can fail in ways they do
    # not foresee. That must skip the file, not stop the record's columns and other files.
    def read_file(path, blob)
      RagOnRails.extractor.call(path, filename: blob.filename.to_s, content_type: blob.content_type)
    rescue ExtractionError
      raise
    rescue StandardError => e
      raise ExtractionError, "It could not be read (#{e.class}: #{e.message.to_s.truncate(200)})."
    end

    def not_indexed(attachment, reason)
      RagOnRails.logger.error("[rag_on_rails] #{@model.name}##{@record.id} `#{attachment.name}` #{attachment.blob.filename} was not indexed. #{reason}")
      nil
    end

    # A small file can still hold a lot of text (50 MB of .txt is 50 million
    # characters, tens of thousands of embeddings), so only the first
    # `indexing.max_file_chars` are indexed.
    def limit_text(sections, attachment)
      budget = RagOnRails.config[:indexing][:max_file_chars]
      total = sections.sum { |section| section.text.length }
      return sections if total <= budget

      RagOnRails.logger.warn("[rag_on_rails] #{@model.name}##{@record.id} #{attachment.blob.filename} has #{total} characters of text; " \
                             "only the first #{budget} (`indexing.max_file_chars`) were indexed.")
      sections.each_with_object([]) do |section, kept|
        break kept if budget <= 0

        kept << Extractors::Section.new(section.text[0, budget], section.location)
        budget -= section.text.length
      end
    end

    # --- Shared ---

    # parts: [[text, context, extra columns], ...] -> rows for rag_chunks
    def build_rows(parts, source, digest)
      passages = parts.flat_map do |text, context, extra|
        RagOnRails.chunker.call(text).map { |passage| [passage, context, extra] }
      end
      return [] if passages.empty?

      vectors = RagOnRails.embedder.embed_documents(passages.map { |passage, context, _| Chunk.text_for(context, passage) })
      now = Time.current
      passages.zip(vectors).each_with_index.map do |((passage, context, extra), vector), position|
        { record_type: @model.base_class.name, record_id: @record.id.to_s, column_name: source.to_s, position: position,
          content: passage, context: context, digest: digest, embedding_model: RagOnRails.embedder.model,
          embedding: vector, created_at: now, updated_at: now, **extra }
      end
    end

    # Embedding is slow, so it happens before the lock. If the record (or file)
    # changed in the meantime, leave it: that change queued its own job.
    def store(source, digest, rows, attachment: nil)
      @model.transaction do
        current = @model.unscoped.lock.find_by(@model.primary_key => @record.id)
        next false if current.nil? || yield(current) != digest
        next false if attachment && !ActiveStorage::Attachment.exists?(attachment.id)

        existing = chunks.where(column_name: source.to_s)
        existing = existing.where(attachment_id: attachment.id.to_s) if attachment
        existing.delete_all
        Chunk.insert_all!(rows) if rows.any?
        true
      end
    end
  end
end
