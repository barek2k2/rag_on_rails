# frozen_string_literal: true

module RagOnRails
  # Measures retrieval against known questions, so a config change can be judged
  # by numbers. Does not call the reasoning model.
  class Evaluator
    Outcome = Struct.new(:question, :status, :rank, :detail, keyword_init: true)

    HINTS = {
      not_found: "search missed it: try hybrid search, larger top_k, better context or chunking",
      ranked_low: "found but not kept: enable rerank, lower min_score or raise final_k",
      false_match: "should have no answer: raise rerank.min_score"
    }.freeze

    def self.load(path)
      raise ConfigurationError, "No test questions found at #{path}" unless File.exist?(path)

      cases = YAML.safe_load(File.read(path)) || []
      raise ConfigurationError, "#{path} has no questions yet. Add some, the file shows the format." if cases.empty?

      new(cases)
    rescue Psych::SyntaxError => e
      raise ConfigurationError, "#{path} is not valid YAML: #{e.problem} at line #{e.line}, column #{e.column}"
    end

    # cases: [{ "model" => "Policy", "question" => "...", "expect" => { "slug" => "returns" } }]
    # `expect: none` means the right result is no answer at all.
    def initialize(cases)
      @cases = cases.map(&:deep_stringify_keys)
      @cases.each do |test|
        missing = %w[model question expect] - test.keys
        raise ConfigurationError, "A test question is missing #{missing.join(', ')}: #{test.inspect}" if missing.any?
      end
    end

    def outcomes
      @outcomes ||= @cases.map { |test| evaluate(test) }
    end

    def summary
      answerable = outcomes.reject { |outcome| %i[correctly_empty false_match].include?(outcome.status) }
      empty = outcomes - answerable
      {
        found_rate: rate(answerable) { |outcome| outcome.status != :not_found },
        kept_rate: rate(answerable) { |outcome| outcome.status == :kept },
        mean_reciprocal_rank: answerable.empty? ? nil : answerable.sum { |outcome| outcome.rank ? 1.0 / outcome.rank : 0.0 } / answerable.size,
        correctly_empty_rate: rate(empty) { |outcome| outcome.status == :correctly_empty }
      }
    end

    def to_s
      numbers = summary
      lines = ["#{outcomes.size} questions"]
      lines << "  Found by search:        #{percent(numbers[:found_rate])}"
      lines << "  Kept for the LLM:       #{percent(numbers[:kept_rate])}"
      lines << "  Mean reciprocal rank:   #{numbers[:mean_reciprocal_rank] ? format('%.2f', numbers[:mean_reciprocal_rank]) : 'n/a'}"
      lines << "  Correctly unanswered:   #{percent(numbers[:correctly_empty_rate])}"
      failures = outcomes.select { |outcome| HINTS.key?(outcome.status) }
      lines << "" << "Failures:" if failures.any?
      failures.each { |failure| lines << "  - #{failure.question}" << "      #{failure.detail} #{HINTS[failure.status]}" }
      lines.join("\n")
    end

    private

    def evaluate(test)
      model = RagOnRails.askable_model(test.fetch("model"))
      question = test.fetch("question")
      expect = test.fetch("expect")
      search = model.askable_search(question)

      if expect == "none"
        # Fallback passages reach the reasoning model, which declines them; only passages that cleared min_score count.
        cleared = search.kept.reject { |candidate| candidate.reason == "kept (fallback)" }
        status = cleared.any? ? :false_match : :correctly_empty
        return Outcome.new(question: question, status: status, detail: "#{cleared.size} passages above min_score;")
      end

      record = model.unscoped.find_by(expect)
      raise ConfigurationError, "No #{model.name} matches `expect: #{expect}` for the question \"#{question}\"" unless record

      id = record.id.to_s
      position = search.candidates.index { |candidate| candidate.record_id == id }
      return Outcome.new(question: question, status: :not_found, detail: "not in #{search.candidates.size} candidates;") unless position

      kept = search.kept.any? { |candidate| candidate.record_id == id }
      Outcome.new(question: question, status: kept ? :kept : :ranked_low, rank: position + 1, detail: "ranked #{(position + 1).ordinalize};")
    end

    def rate(list) = list.empty? ? nil : list.count { |item| yield item }.fdiv(list.size)
    def percent(value) = value ? "#{(value * 100).round}%" : "n/a"
  end
end
