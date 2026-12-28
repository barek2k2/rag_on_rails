# frozen_string_literal: true

module RagOnRails
  # search -> merge -> rerank -> good enough? (else widen and retry) -> final K
  class Retriever
    Attempt = Struct.new(:vector_k, :keyword_k, :candidates, :best_score, keyword_init: true)

    attr_reader :question, :model, :candidates, :attempts, :notes

    def initialize(model:, scope:, question:, columns: nil, config: RagOnRails.config)
      @model = model
      @scope = scope
      @question = question.to_s.strip
      @columns = resolve_columns(columns)
      @config = config
      @attempts = []
      @notes = []
      @candidates = []
      raise ArgumentError, "Ask a question, it was blank" if @question.empty?
    end

    def call
      Setup.verify!(@model)
      check_index!
      vector_k = retrieval[:vector_top_k]
      keyword_k = retrieval[:keyword_top_k]
      known = {}

      loop do
        before = known.size
        search(vector_k, keyword_k, known)
        @candidates = known.values.sort_by { |candidate| [-candidate.order_score, candidate.chunk.id] }
        best = rerank? ? @candidates.first&.rerank_score : nil
        @attempts << Attempt.new(vector_k: vector_k, keyword_k: keyword_k, candidates: known.size, best_score: best)
        break unless retry?(best, grew: known.size > before)

        vector_k = (vector_k * retrieval[:adaptive][:multiplier]).ceil
        keyword_k = (keyword_k * retrieval[:adaptive][:multiplier]).ceil
      end

      choose
      self
    end

    def kept = @candidates.select(&:kept)

    private

    def retrieval = @config[:retrieval]
    def rerank? = @config[:rerank][:enabled]

    def retry?(best, grew:)
      adaptive = retrieval[:adaptive]
      # Without rerank scores there is no reliable signal that results are poor.
      rerank? && adaptive[:enabled] && grew && @attempts.size <= adaptive[:max_retries] &&
        (best.nil? || best < @config[:rerank][:min_score])
    end

    def search(vector_k, keyword_k, known)
      mode = retrieval[:search]
      vector_hits = mode == "keyword" ? [] : vector_searcher.call(vector_k)
      use_keyword = %w[keyword hybrid].include?(mode) || (mode == "fallback" && vector_hits.empty?)
      keyword_hits = use_keyword ? keyword_searcher.call(keyword_k) : []

      vector_hits.each.with_index(1) do |(chunk, similarity), rank|
        candidate = known[chunk.id] ||= Candidate.new(chunk: chunk)
        candidate.vector_rank = rank
        candidate.similarity = similarity
      end
      keyword_hits.each.with_index(1) do |(chunk, score), rank|
        candidate = known[chunk.id] ||= Candidate.new(chunk: chunk)
        candidate.keyword_rank = rank
        candidate.keyword_score = score
      end
      known.each_value(&:fuse!)
      rerank(known.values.reject(&:rerank_score)) if rerank?
    end

    def rerank(unscored)
      return if unscored.empty?

      scores = RagOnRails.reranker.score(@question, unscored.map(&:text))
      unscored.zip(scores) { |candidate, score| candidate.rerank_score = score }
    end

    def choose
      final_k = retrieval[:final_k]
      minimum = @config[:rerank][:min_score]
      relevant = rerank? ? @candidates.count { |candidate| candidate.rerank_score >= minimum } : @candidates.size

      count =
        if relevant.zero? then 0
        elsif rerank? && final_k[:mode] == "score" then relevant.clamp(final_k[:min], final_k[:max])
        else final_k[:fixed]
        end

      @candidates.each_with_index do |candidate, index|
        candidate.kept = index < count
        candidate.reason =
          if candidate.kept then "kept"
          elsif rerank? && candidate.rerank_score < minimum then "below min_score"
          else "outside final K"
          end
      end
    end

    def vector_searcher
      @vector_searcher ||= Searchers::Vector.new(chunks, RagOnRails.embedder.embed_query(@question),
                                                 min_similarity: retrieval[:min_similarity])
    end

    def keyword_searcher
      @keyword_searcher ||= Searchers::Keyword.new(chunks, @question, language: retrieval[:keyword_language])
    end

    def indexed = Chunk.where(record_type: @model.base_class.name, column_name: @columns)

    # Only chunks whose record is inside the caller's scope. The filter runs in
    # the same SQL query as the search, so other records are never even ranked.
    def chunks
      @chunks ||= indexed.where(embedding_model: RagOnRails.embedder.model).where(record_id: scoped_ids)
    end

    def scoped_ids
      scope = @scope
      if scope.eager_loading?
        associations = scope.eager_load_values + scope.includes_values
        scope = scope.except(:eager_load, :includes).left_outer_joins(*associations)
      end
      scope = scope.except(:includes, :preload)
      scope = scope.except(:order) unless scope.limit_value || scope.offset_value
      key = "#{@model.quoted_table_name}.#{@model.connection.quote_column_name(@model.primary_key)}"
      scope.reselect(Arel.sql("CAST(#{key} AS varchar)"))
    end

    def check_index!
      current = RagOnRails.embedder.model
      stale = indexed.where.not(embedding_model: current).pick(:embedding_model)
      if indexed.where(embedding_model: current).exists?
        note "Some #{@model.name} records are still indexed with `#{stale}` and were not searched. Run rails rag:index." if stale
      elsif stale
        raise StaleIndexError, "#{@model.name} is indexed with `#{stale}` but `embedding.model` is `#{current}`. " \
                               "Their vectors cannot be compared. Run: rails \"rag:index[#{@model.name}]\""
      else
        note "Nothing is indexed for #{@model.name} yet. Run: rails \"rag:index[#{@model.name}]\""
      end
    end

    def note(message)
      @notes << message
      RagOnRails.logger.warn("[rag_on_rails] #{message}")
    end

    def resolve_columns(columns)
      allowed = @model.askable_columns
      return allowed.map(&:to_s) if columns.nil?

      wanted = Array(columns).map(&:to_sym)
      unknown = wanted - allowed
      raise ArgumentError, "Not askable on #{@model.name}: #{unknown.join(', ')}" if unknown.any?

      wanted.map(&:to_s)
    end
  end
end
