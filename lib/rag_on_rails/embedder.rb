# frozen_string_literal: true

module RagOnRails
  # Turns text into vectors through any OpenAI-compatible /embeddings endpoint.
  class Embedder
    def initialize(settings, client: Client.new(:embedding, settings))
      @settings = settings
      @client = client
    end

    def model = @settings[:model]
    def dimensions = @settings[:dimensions]

    # Anything here that changes makes stored vectors out of date.
    def signature = [model, dimensions, @settings[:document_prefix]]

    def embed_documents(texts) = embed(texts, @settings[:document_prefix])
    def embed_query(text) = embed([text], @settings[:query_prefix]).first

    private

    def embed(texts, prefix)
      texts.each_slice(@settings[:batch_size]).flat_map do |batch|
        body = @client.post("/embeddings", { model: model, input: batch.map { |text| "#{prefix}#{text}" } })
        rows = body.is_a?(Hash) ? Array(body["data"]).sort_by { |row| row["index"].to_i } : []
        vectors = rows.map { |row| row["embedding"] }
        raise ResponseError, "Asked for #{batch.size} embeddings, got #{vectors.size}" unless vectors.size == batch.size

        vectors.each { |vector| check_dimensions!(vector) }
      end
    end

    def check_dimensions!(vector)
      return if vector.is_a?(Array) && vector.size == dimensions

      raise ResponseError, "`#{model}` returned #{Array(vector).size} dimensions but `embedding.dimensions` is #{dimensions}. " \
                           "Update the setting and the rag_chunks column, then re-index."
    end
  end
end
