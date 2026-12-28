# frozen_string_literal: true

require "erb"
require "ipaddr"
require "uri"
require "yaml"

module RagOnRails
  class Configuration
    DEFAULTS = {
      embedding: {
        base_url: "http://localhost:11434/v1", api_key: nil, allow_external: false, timeout: 60,
        model: "nomic-embed-text", dimensions: 768, batch_size: 32,
        query_prefix: "", document_prefix: ""
      },
      reasoning: {
        base_url: "http://localhost:11434/v1", api_key: nil, allow_external: false, timeout: 180,
        model: "llama3.1", temperature: 0.1, max_tokens: nil, no_answer_text: "I don't know."
      },
      chunking: {
        strategy: "paragraph", max_chars: 1200, min_chars: 300, breakpoint_percentile: 90
      },
      retrieval: {
        search: "hybrid", vector_top_k: 50, keyword_top_k: 50, min_similarity: 0.0,
        keyword_language: "english",
        adaptive: { enabled: true, max_retries: 1, multiplier: 3 },
        final_k: { mode: "score", fixed: 5, min: 2, max: 10 }
      },
      rerank: {
        enabled: true, base_url: "http://localhost:8081/v1", api_key: nil, allow_external: false,
        timeout: 60, api: "jina", model: "bge-reranker-v2-m3", activation: "none", min_score: 0.3
      },
      indexing: { async: true, queue: "default" }
    }.freeze

    CHOICES = {
      %i[chunking strategy] => %w[paragraph semantic],
      %i[retrieval search] => %w[vector keyword hybrid fallback],
      %i[retrieval final_k mode] => %w[fixed score],
      %i[rerank api] => %w[jina tei],
      %i[rerank activation] => %w[none sigmoid]
    }.freeze

    POSITIVE = [
      %i[embedding dimensions], %i[embedding batch_size], %i[chunking max_chars],
      %i[retrieval vector_top_k], %i[retrieval keyword_top_k], %i[retrieval final_k fixed],
      %i[retrieval final_k min], %i[retrieval final_k max], %i[retrieval adaptive multiplier]
    ].freeze

    LOCAL_NETWORKS = %w[127.0.0.0/8 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 ::1/128 fc00::/7].map { |net| IPAddr.new(net) }.freeze

    class << self
      # Reads config/rag_on_rails.yml. A top-level key named after the current
      # Rails environment (e.g. `production:`) is merged over the rest.
      def load(path = default_path, env: default_env)
        return new unless path && File.exist?(path)

        data = parse(path)
        raise ConfigurationError, "#{path} must contain a mapping" unless data.is_a?(Hash)

        env_data = env ? data[env.to_s] : nil
        shared = data.except("development", "test", "production", "staging", env.to_s)
        new(shared.deep_merge(env_data || {}))
      end

      def local_url?(url)
        host = URI.parse(url.to_s).hostname.to_s.downcase
        return false if host.empty?
        return true if host == "localhost" || host.end_with?(".localhost", ".local", ".internal")

        begin
          address = IPAddr.new(host)
          LOCAL_NETWORKS.any? { |network| network.include?(address) }
        rescue IPAddr::InvalidAddressError
          !host.include?(".") # bare names such as a Docker Compose service
        end
      rescue URI::InvalidURIError
        false
      end

      def parse(path)
        YAML.safe_load(ERB.new(File.read(path)).result, aliases: true) || {}
      rescue Psych::SyntaxError => e
        raise ConfigurationError, "#{path} is not valid YAML: #{e.problem} at line #{e.line}, column #{e.column}. Check the indentation and quotes there."
      rescue Psych::Exception => e
        raise ConfigurationError, "#{path} could not be read: #{e.message}"
      end

      def default_path = defined?(Rails) && Rails.respond_to?(:root) && Rails.root ? Rails.root.join("config/rag_on_rails.yml").to_s : nil
      def default_env = defined?(Rails) && Rails.respond_to?(:env) ? Rails.env : nil

      private :parse, :default_env
    end

    attr_reader :to_h

    def initialize(values = {})
      values = (values || {}).deep_symbolize_keys
      reject_unknown_keys!(values, DEFAULTS)
      @to_h = DEFAULTS.deep_merge(values)
      validate!
    end

    def [](section) = to_h.fetch(section)
    def merge(overrides) = self.class.new(to_h.deep_merge(overrides.deep_symbolize_keys))

    private

    def reject_unknown_keys!(values, allowed, path = [])
      values.each do |key, value|
        name = [*path, key].join(".")
        raise ConfigurationError, "Unknown setting `#{name}`. Allowed here: #{allowed.keys.join(', ')}" unless allowed.key?(key)
        next unless allowed[key].is_a?(Hash)
        raise ConfigurationError, "`#{name}` must be a mapping" unless value.is_a?(Hash)

        reject_unknown_keys!(value, allowed[key], [*path, key])
      end
    end

    def validate!
      CHOICES.each do |path, allowed|
        value = to_h.dig(*path)
        raise ConfigurationError, "`#{path.join('.')}` is #{value.inspect}, expected one of: #{allowed.join(', ')}" unless allowed.include?(value)
      end
      POSITIVE.each do |path|
        value = to_h.dig(*path)
        raise ConfigurationError, "`#{path.join('.')}` must be a number above 0" unless value.is_a?(Numeric) && value.positive?
      end
      final_k = to_h[:retrieval][:final_k]
      raise ConfigurationError, "`retrieval.final_k.min` cannot be greater than `max`" if final_k[:min] > final_k[:max]

      %i[embedding reasoning].each { |section| validate_url!(section) }
      validate_url!(:rerank) if to_h[:rerank][:enabled]
    end

    def validate_url!(section)
      settings = to_h[section]
      url = settings[:base_url].to_s
      raise ConfigurationError, "`#{section}.base_url` must start with http:// or https://" unless url.match?(%r{\Ahttps?://[^/]}i)
      return if settings[:allow_external] || self.class.local_url?(url)

      raise ConfigurationError,
            "`#{section}.base_url` (#{url}) is not a local address, so your text would leave your network. " \
            "Set `#{section}.allow_external: true` if you want that."
    end
  end
end
