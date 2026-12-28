# frozen_string_literal: true

module RagOnRails
  Citation = Struct.new(:number, :record, :column, :passage, keyword_init: true)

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
        Citation.new(number: number, record: record, column: candidate.column, passage: candidate.chunk.content) if record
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
