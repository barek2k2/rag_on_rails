# frozen_string_literal: true

module RagOnRails
  # Shows why each candidate was kept or dropped. `puts result.explain`
  class Explanation
    def initialize(retriever)
      @retriever = retriever
    end

    def candidates = @retriever.candidates
    def attempts = @retriever.attempts
    def notes = @retriever.notes

    def to_s(limit: 20)
      lines = ["Question: #{@retriever.question}"]
      attempts.each.with_index(1) do |attempt, number|
        best = attempt.best_score ? ", best rerank score #{format('%.2f', attempt.best_score)}" : ""
        lines << "Search #{number}: vector top #{attempt.vector_k}, keyword top #{attempt.keyword_k} -> #{attempt.candidates} candidates#{best}"
      end
      lines.concat(notes.map { |note| "Note: #{note}" })
      lines << "" << format("%-4s %-18s %-20s %-13s %-13s %-7s %-16s %s", "#", "record", "source", "vector", "keyword", "rerank", "result", "passage")
      candidates.first(limit).each.with_index(1) { |candidate, position| lines << row(candidate, position) }
      lines << "... and #{candidates.size - limit} more" if candidates.size > limit
      lines.join("\n")
    end

    alias inspect to_s

    private

    def row(candidate, position)
      format("%-4s %-18s %-20s %-13s %-13s %-7s %-16s %s", position,
             "#{candidate.chunk.record_type}##{candidate.record_id}".truncate(18), source(candidate).truncate(20),
             search_cell(candidate.vector_rank, candidate.similarity), search_cell(candidate.keyword_rank, candidate.keyword_score),
             candidate.rerank_score ? format("%.2f", candidate.rerank_score) : "-", candidate.reason, candidate.chunk.content.squish.truncate(50))
    end

    def source(candidate)
      return candidate.column.to_s unless candidate.filename

      [candidate.filename, candidate.location&.sub("page ", "p")&.sub("slide ", "s")].compact.join(" ")
    end

    def search_cell(rank, score) = rank ? "#{rank.ordinalize} (#{format('%.2f', score)})" : "-"
  end
end
