# frozen_string_literal: true

module RagOnRails
  # Checks every part of the setup and says how to fix what is wrong: rails rag:check
  class HealthCheck
    Check = Struct.new(:name, :ok, :message)

    def call
      config = check("config") { config_file }
      return [config] unless config.ok # everything else depends on it

      checks = [config, check("database") { database }, check("embedding") { embedding }]
      checks << check("rerank") { rerank } if RagOnRails.config[:rerank][:enabled]
      checks << check("reasoning") { reasoning }
      # Without the table every model would only repeat the database error.
      checks.concat(RagOnRails.model_names.map { |name| check(name) { model(name) } }) if checks[1].ok
      checks
    end

    private

    def check(name)
      Check.new(name, true, yield)
    rescue Error, ActiveRecord::ActiveRecordError => e
      Check.new(name, false, e.message.squish)
    end

    def config_file
      path = Configuration.default_path
      RagOnRails.config
      return "no Rails app, using the current settings" unless path
      raise ConfigurationError, "config/rag_on_rails.yml is missing. Run: rails generate rag_on_rails:install" unless File.exist?(path)

      "config/rag_on_rails.yml is valid"
    end

    def database
      Setup.verify_database!
      "pgvector and the #{Setup::TABLE} table are ready"
    end

    def embedding
      size = RagOnRails.embedder.embed_query("hello").size
      "#{RagOnRails.embedder.model} returned #{size} dimensions"
    end

    def rerank
      good, bad = RagOnRails.reranker.score("What is the capital of France?", ["Paris is the capital of France.", "Bananas are yellow."])
      if bad >= good
        raise ResponseError, "The reranker did not score a relevant passage (#{good.round(2)}) above an irrelevant one (#{bad.round(2)}). " \
                             "Is `#{RagOnRails.config[:rerank][:model]}` a reranker model?"
      end

      "relevant passage #{good.round(2)}, irrelevant passage #{bad.round(2)}"
    end

    def reasoning
      passage = Struct.new(:text).new("The office opens at 9.")
      reply = RagOnRails.reasoner.answer("When does the office open?", [passage])
      raise ResponseError, "The model could not answer a trivial question from its passage. Try a larger model." unless reply

      "replied: #{reply.squish.truncate(80)}"
    end

    def model(name)
      model = RagOnRails.askable_model(name)
      Setup.verify_columns!(model)
      indexed = Chunk.where(record_type: model.base_class.name, embedding_model: RagOnRails.embedder.model).distinct.count(:record_id)
      total = model.unscoped.count
      raise SetupError, "None of its #{total} records are indexed. Run: rails \"rag:index[#{name}]\"" if indexed.zero? && total.positive?

      "#{indexed} of #{total} records indexed"
    end
  end
end
