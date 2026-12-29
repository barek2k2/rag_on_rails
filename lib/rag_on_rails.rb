# frozen_string_literal: true

require "active_record"
require "active_support"
require "active_support/core_ext"
require "neighbor"

require_relative "rag_on_rails/version"
require_relative "rag_on_rails/errors"
require_relative "rag_on_rails/configuration"

module RagOnRails
  extend ActiveSupport::Autoload

  eager_autoload do
    autoload :Candidate
    autoload :Client
    autoload :Embedder
    autoload :Evaluator
    autoload :Explanation
    autoload :HealthCheck
    autoload :Indexer
    autoload :Model
    autoload :Reasoner
    autoload :Reranker
    autoload :Result
    autoload :Retriever
    autoload :Setup
    autoload :Splitter
  end

  # These inherit from Active Record / Active Job, so they load on first use.
  autoload :Chunk, "rag_on_rails/chunk"
  autoload :IndexJob, "rag_on_rails/index_job"

  module Chunkers
    autoload :Paragraph, "rag_on_rails/chunkers/paragraph"
    autoload :Semantic, "rag_on_rails/chunkers/semantic"
  end

  module Searchers
    autoload :Vector, "rag_on_rails/searchers/vector"
    autoload :Keyword, "rag_on_rails/searchers/keyword"
  end

  autoload :Extractors, "rag_on_rails/extractors"

  class << self
    # Swap in your own implementations. Each needs only the methods listed:
    #   embedder  #embed_documents(texts) #embed_query(text) #model #dimensions #signature
    #   reranker  #score(question, texts) -> array of 0..1 floats, in order
    #   reasoner  #answer(question, candidates) -> string
    #   chunker   #call(text) -> array of strings, #signature
    #   extractor #call(path, filename:, content_type:) -> array of Extractors::Section, #signature
    attr_accessor :setup_verified # :nodoc:
    attr_writer :embedder, :reranker, :reasoner, :chunker, :extractor

    # Sends indexing to your own job runner instead of Active Job. A callable
    # that takes a model name, an id and a queue name (the model's `queue:`, or
    # `indexing.queue`); its worker calls RagOnRails.index_record:
    #   RagOnRails.enqueue = ->(model_name, id, queue) { RagIndexWorker.set(queue: queue).perform_async(model_name, id) }
    # A callable that takes only (model_name, id) works too.
    attr_accessor :enqueue

    # Indexes one record now, or removes its passages if it no longer exists.
    # For workers behind RagOnRails.enqueue. It raises on errors, so the
    # worker's own retries apply (FileMissingError while an upload finishes).
    def index_record(model_name, id) = IndexJob.index(model_name, id)

    Override = Struct.new(:value) # :nodoc: wraps the mode, since false is one

    # Overrides every model's `index:` inside the block, for this thread:
    #   RagOnRails.indexing(:inline) { ... }  tests and seeds: index at once, no job runner
    #   RagOnRails.indexing(false) { import }  bulk imports: index once afterwards with Model.index_askable!
    #   RagOnRails.indexing(:async) { ... }    force background jobs
    def indexing(mode)
      Model.check_mode!(mode, "RagOnRails.indexing")
      previous = indexing_override
      ActiveSupport::IsolatedExecutionState[:rag_on_rails_indexing] = Override.new(mode)
      yield
    ensure
      ActiveSupport::IsolatedExecutionState[:rag_on_rails_indexing] = previous if Model::MODES.include?(mode)
    end

    def indexing_override = ActiveSupport::IsolatedExecutionState[:rag_on_rails_indexing] # :nodoc:

    def config
      @config ||= Configuration.load
    end

    # Overrides values on top of the YAML file, e.g.
    #   RagOnRails.configure(rerank: { enabled: false })
    def configure(overrides)
      self.config = config.merge(overrides)
    end

    def config=(config)
      @config = config
      @embedder = @reranker = @reasoner = @chunker = @extractor = @setup_verified = nil
    end

    def embedder = @embedder ||= Embedder.new(config[:embedding])
    def reranker = @reranker ||= Reranker.new(config[:rerank])
    def reasoner = @reasoner ||= Reasoner.new(config[:reasoning])
    def extractor = @extractor ||= Extractors::Default.new

    def chunker
      @chunker ||= Chunkers.const_get(config[:chunking][:strategy].camelize).new(config[:chunking])
    end

    # Names, not classes, so development code reloading does not leave stale references.
    def model_names = @model_names ||= Set.new

    # Looks up a model by name, for rake tasks and evaluation files.
    def askable_model(name)
      model = name.to_s.safe_constantize
      raise ConfigurationError, "There is no model called `#{name}`. Names are case-sensitive, like `Policy`." unless model.is_a?(Class) && model < ActiveRecord::Base
      raise ConfigurationError, "`#{name}` is not askable. Add a line such as `askable :body` to the model." unless model.respond_to?(:askable_columns)

      model
    end

    def logger
      (defined?(Rails) && Rails.respond_to?(:logger) && Rails.logger) || ActiveRecord::Base.logger || (@logger ||= Logger.new($stderr))
    end
  end
end

ActiveSupport.on_load(:active_record) { extend RagOnRails::Model }
# Re-index a record when a file is attached to it, replaced or removed.
ActiveSupport.on_load(:active_storage_attachment) do
  prepend RagOnRails::Model::AttachmentHooks
  ActiveStorage::Attached::One.prepend(RagOnRails::Model::DetachHook)
  ActiveStorage::Attached::Many.prepend(RagOnRails::Model::DetachHook)
end

require_relative "rag_on_rails/railtie" if defined?(Rails::Railtie)
