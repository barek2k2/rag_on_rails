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

  class << self
    # Swap in your own implementations. Each needs only the methods listed:
    #   embedder  #embed_documents(texts) #embed_query(text) #model #dimensions #signature
    #   reranker  #score(question, texts) -> array of 0..1 floats, in order
    #   reasoner  #answer(question, candidates) -> string
    #   chunker   #call(text) -> array of strings, #signature
    attr_accessor :setup_verified # :nodoc:
    attr_writer :embedder, :reranker, :reasoner, :chunker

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
      @embedder = @reranker = @reasoner = @chunker = @setup_verified = nil
    end

    def embedder = @embedder ||= Embedder.new(config[:embedding])
    def reranker = @reranker ||= Reranker.new(config[:rerank])
    def reasoner = @reasoner ||= Reasoner.new(config[:reasoning])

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

require_relative "rag_on_rails/railtie" if defined?(Rails::Railtie)
