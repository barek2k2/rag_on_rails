# frozen_string_literal: true

module RagOnRails
  # Scores (question, passage) pairs with a local cross-encoder.
  #
  #   api: jina  POST {base_url}/rerank {query, documents}  llama.cpp, vLLM and similar
  #   api: tei   POST {base_url}/rerank {query, texts}      Hugging Face text-embeddings-inference
  class Reranker
    def initialize(settings, client: Client.new(:rerank, settings))
      @settings = settings
      @client = client
    end

    # Returns one score between 0 and 1 per text, in the order given.
    def score(question, texts)
      return [] if texts.empty?

      rows = @settings[:api] == "tei" ? tei(question, texts) : jina(question, texts)
      scores = Array.new(texts.size)
      rows.each { |index, value| scores[index] = value.to_f if index.is_a?(Integer) && index.between?(0, texts.size - 1) && value }
      raise ResponseError, "The reranker scored #{scores.compact.size} of #{texts.size} passages" if scores.any?(&:nil?)

      normalize(scores)
    end

    private

    def jina(question, texts)
      body = @client.post("/rerank", { model: @settings[:model], query: question, documents: texts, top_n: texts.size })
      Array(body.is_a?(Hash) ? body["results"] || body["data"] : body).map { |row| [row["index"], row["relevance_score"] || row["score"]] }
    end

    def tei(question, texts)
      Array(@client.post("/rerank", { query: question, texts: texts, truncate: true })).map { |row| [row["index"], row["score"]] }
    end

    def normalize(scores)
      return scores.map { |score| 1.0 / (1.0 + Math.exp(-score)) } if @settings[:activation] == "sigmoid"
      return scores if scores.all? { |score| score.between?(0.0, 1.0) }

      raise ResponseError, "The reranker returned raw scores outside 0..1 (#{scores.min.round(2)} to #{scores.max.round(2)}). " \
                           "Set `rerank.activation: sigmoid`."
    end
  end
end
