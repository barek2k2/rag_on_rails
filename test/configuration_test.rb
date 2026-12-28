# frozen_string_literal: true

require "test_helper"
require "tempfile"

class ConfigurationTest < TestCase
  Configuration = RagOnRails::Configuration

  def test_blocks_external_servers_unless_allowed
    %w[embedding reasoning rerank].each do |section|
      error = assert_raises(RagOnRails::ConfigurationError) { Configuration.new(section => { base_url: "https://api.example.com/v1" }) }
      assert_match "#{section}.allow_external", error.message
      assert Configuration.new(section => { base_url: "https://api.example.com/v1", allow_external: true })
    end
  end

  def test_local_urls
    %w[http://localhost:1/v1 http://127.0.0.1 http://[::1]:80 http://192.168.1.5 http://ollama:11434/v1 http://gpu.local http://host.docker.internal:1].each { |url| assert Configuration.local_url?(url), url }
    %w[http://8.8.8.8 https://localhost.evil.com https://api.openai.com http://127.0.0.1@evil.com http://169.254.169.254].each { |url| refute Configuration.local_url?(url), url }
  end

  def test_rejects_typos_and_bad_values
    assert_match "retrieval.top_k", assert_raises(RagOnRails::ConfigurationError) { Configuration.new(retrieval: { top_k: 5 }) }.message
    assert_raises(RagOnRails::ConfigurationError) { Configuration.new(retrieval: { search: "magic" }) }
    assert_raises(RagOnRails::ConfigurationError) { Configuration.new(retrieval: { final_k: { min: 20 } }) }
    assert_raises(RagOnRails::ConfigurationError) { Configuration.new(embedding: { dimensions: 0 }) }
  end

  def test_yaml_with_erb_and_environment_section
    Tempfile.create("config") do |file|
      file.write("rerank:\n  min_score: <%= 0.1 + 0.4 %>\nproduction:\n  rerank:\n    enabled: false\n")
      file.flush
      assert_equal 0.5, Configuration.load(file.path, env: "test")[:rerank][:min_score]
      assert_equal true, Configuration.load(file.path, env: "test")[:rerank][:enabled]
      assert_equal false, Configuration.load(file.path, env: "production")[:rerank][:enabled]
    end
  end

  def test_wrong_vector_size_from_the_server
    use_config(embedding: { dimensions: 5 })
    assert_match "embedding.dimensions", assert_raises(RagOnRails::ResponseError) { RagOnRails.embedder.embed_query("x") }.message
  end
end
