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
      checks << check("jobs") { jobs }
      checks << check("files") { files } if file_models.any?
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

      # The largest pair the gem sends: a question cut to Retriever::SEARCH_CHARS and a full-size
      # passage. It is too much for llama-server's default batch of 512 tokens.
      sample = "Order #A-1042 (2 items, $59.90) ships to 412 Palafox St, Suite 200; refund in 5-10 days. "
      question = (sample * 20).first(Retriever::SEARCH_CHARS)
      RagOnRails.reranker.score(question, [(sample * 40).first(RagOnRails.config[:chunking][:max_chars])])

      "relevant passage #{good.round(2)}, irrelevant passage #{bad.round(2)}"
    end

    def reasoning
      passage = Struct.new(:text).new("The office opens at 9.")
      reply = RagOnRails.reasoner.answer("When does the office open?", [passage])
      raise ResponseError, "The model could not answer a trivial question from its passage. Try a larger model." unless reply

      "replied: #{reply.squish.truncate(80)}"
    end

    # Where indexing runs. Active Job's `async` adapter, the default when an app
    # sets none, runs jobs in threads of the web process and loses queued ones on
    # restart, so it fails here in production.
    def jobs
      async = askable_models.select { |model| Model.mode_for(model) == :async }
      return "no model indexes in a background job (index: :inline or false, or indexing.mode: inline or false)" if async.empty?

      queues = async.map { |model| Model.queue_for(model) }.uniq.map { |queue| "`#{queue}`" }.join(", ")
      return "indexing goes to RagOnRails.enqueue, queue #{queues}" if RagOnRails.enqueue

      adapter = IndexJob.queue_adapter_name.to_s
      if adapter == "async" && production?
        raise SetupError, "Active Job uses the `async` adapter, which runs indexing inside the web process and loses " \
                          "queued jobs on a restart or deploy. Set config.active_job.queue_adapter (Solid Queue, Sidekiq, " \
                          "GoodJob...), set RagOnRails.enqueue for another job runner, or index those models with " \
                          "`index: :inline` or `indexing.mode: inline`."
      end

      note = { "async" => ", inside the app process: fine in development, not in production",
               "inline" => ", inside the save" }[adapter]
      "Active Job `#{adapter}` adapter, queue #{queues}#{note}"
    end

    def production? = defined?(Rails) && Rails.respond_to?(:env) && Rails.env.production?

    def askable_models = RagOnRails.model_names.filter_map { |name| name.safe_constantize }.select { |model| model.respond_to?(:askable_columns) }
    def file_models = askable_models.select { |model| model.askable_files.any? }

    # "index: async on queue `rag_files`", with a note when the mode is a poor fit.
    def mode_of(model)
      case Model.mode_for(model)
      when :async then "index: async on queue `#{Model.queue_for(model)}`"
      when false then "index: false (only rails rag:index indexes it)"
      else
        note = model.askable_files.any? ? "; every upload waits for its file to be read, consider index: :async" : ""
        "index: inline#{note}"
      end
    end

    def files
      extractor = RagOnRails.extractor
      return "using a custom extractor" unless extractor.respond_to?(:formats)

      formats = extractor.formats.map { |name, ok, fix| "#{name}: #{ok ? 'ok' : fix}" }.join("; ")
      raise ExtractionError, formats if extractor.formats.any? { |_, ok, _| !ok }

      formats
    end

    def model(name)
      model = RagOnRails.askable_model(name)
      Setup.verify_columns!(model)
      chunks = Chunk.where(record_type: model.base_class.name, embedding_model: RagOnRails.embedder.model)
      indexed = chunks.distinct.count(:record_id)
      total = model.unscoped.count
      raise SetupError, "None of its #{total} records are indexed. Run: rails \"rag:index[#{name}]\"" if indexed.zero? && total.positive?
      return "#{indexed} of #{total} records indexed; #{mode_of(model)}" if model.askable_files.empty?

      files = chunks.where(column_name: model.askable_files.map(&:to_s)).distinct.count(:attachment_id)
      attached = ActiveStorage::Attachment.where(record_type: model.polymorphic_name, name: model.askable_files.map(&:to_s)).count
      "#{indexed} of #{total} records indexed, #{files} of #{attached} attached files; #{mode_of(model)}"
    end
  end
end
