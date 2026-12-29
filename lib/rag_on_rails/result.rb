# frozen_string_literal: true

module RagOnRails
  # `column` is the column or attachment name. For attached files, `filename`,
  # `location` ("page 3", "slide 2", "sheet Prices" or nil) and `attachment` are set.
  Citation = Struct.new(:number, :record, :column, :passage, :filename, :location, :attachment_id, keyword_init: true) do
    def file? = !attachment_id.nil?
    def attachment = file? ? ActiveStorage::Attachment.find_by(id: attachment_id) : nil
  end

  class Result
    attr_reader :question, :answer, :explain

    def initialize(retriever:, text:, no_answer_text:)
      @question = retriever.question
      @retriever = retriever
      @text = text
      @answer = text || no_answer_text
      @explain = Explanation.new(retriever)
    end

    # False when nothing relevant was found, or the model said the passages don't answer it.
    def answered? = !@text.nil?

    # Every passage given to the reasoning model, whether it was cited or not.
    # Empty when nothing relevant was found.
    def sources
      @sources ||= @retriever.kept.each.with_index(1).filter_map do |candidate, number|
        record = records_by_id[candidate.record_id]
        if record
          Citation.new(number: number, record: record, column: candidate.column, passage: candidate.chunk.content,
                       filename: candidate.filename, location: candidate.location, attachment_id: candidate.attachment_id)
        end
      end
    end

    # The sources the answer actually refers to, in order of first mention.
    def citations
      return [] unless answered?

      @citations ||= @text.scan(/\[(\d+(?:\s*,\s*\d+)*)\]/).flat_map { |(list)| list.split(",").map(&:to_i) }.uniq
                          .filter_map { |number| sources.find { |source| source.number == number } }
    end

    # The cited records, without duplicates.
    def records = citations.map(&:record).uniq

    def to_s = answer

    private

    def records_by_id
      @records_by_id ||= begin
        model = @retriever.model
        ids = @retriever.kept.map(&:record_id).uniq
        ids.empty? ? {} : model.unscoped.where(model.primary_key => ids).index_by { |record| record.id.to_s }
      end
    end
  end
end
