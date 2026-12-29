# frozen_string_literal: true

require "test_helper"
require "tempfile"

class ErrorsTest < TestCase
  class Typo < ActiveRecord::Base
    self.table_name = "policies"
    askable :bdy
  end
  RagOnRails.model_names.delete(Typo.name)

  def error_text(error, &block) = assert_raises(error, &block).message

  def without_table
    connection = ActiveRecord::Base.connection
    connection.execute("ALTER TABLE rag_chunks RENAME TO hidden_chunks")
    RagOnRails.setup_verified = nil
    yield
  ensure
    connection.execute("ALTER TABLE hidden_chunks RENAME TO rag_chunks")
  end

  def test_missing_table
    without_table do
      assert_match "rails generate rag_on_rails:install", error_text(RagOnRails::SetupError) { Policy.ask("refund") }
      RagOnRails::Setup.stub(:migration_file?, true) do
        assert_match "Run: rails db:migrate", error_text(RagOnRails::SetupError) { Policy.ask("refund") }
      end
    end
  end

  def test_saving_and_deleting_still_work_when_indexing_cannot
    log = StringIO.new
    RagOnRails.stub(:logger, Logger.new(log)) do
      without_table do
        policy = Policy.create!(body: "refund")
        assert policy.persisted?
        policy.destroy!
        assert_equal 0, Policy.count
      end
      assert_match(/was saved but not indexed.*rag:index\[Policy\]/, log.string)

      use_config(embedding: { base_url: "http://127.0.0.1:1/v1" })
      assert Policy.create!(body: "refund").persisted?
      assert_match "nothing is running on port 1", log.string
    end
  end

  def test_config_that_does_not_match_the_table
    use_config(embedding: { dimensions: 1024 })
    assert_match "is 1024, but the `rag_chunks` table stores vectors with #{FakeModelServer::DIMENSIONS}", error_text(RagOnRails::SetupError) { Policy.ask("refund") }
    use_config(retrieval: { keyword_language: "french" })
    assert_match "created with `english`", error_text(RagOnRails::SetupError) { Policy.ask("refund") }
    use_config(retrieval: { keyword_language: "klingon" })
    assert_match "no text search language `klingon`", error_text(RagOnRails::SetupError) { Policy.ask("refund") }
  end

  def test_model_mistakes
    assert_match "names `bdy`", error_text(RagOnRails::ConfigurationError) { Typo.ask("refund") }
    assert_match "no model called `policy`", error_text(RagOnRails::ConfigurationError) { RagOnRails.askable_model("policy") }
    assert_match "`Account` is not askable", error_text(RagOnRails::ConfigurationError) { RagOnRails.askable_model("Account") }
  end

  def test_broken_files
    Tempfile.create("bad") do |file|
      file.write("embedding:\n  model: [oops\n")
      file.flush
      assert_match(/not valid YAML: .* line 2/, error_text(RagOnRails::ConfigurationError) { RagOnRails::Configuration.load(file.path) })
    end
    assert_match "missing expect", error_text(RagOnRails::ConfigurationError) { RagOnRails::Evaluator.new([{ model: "Policy", question: "x" }]) }
    evaluator = RagOnRails::Evaluator.new([{ model: "Policy", question: "x", expect: { title: "Nope" } }])
    assert_match "No Policy matches", error_text(RagOnRails::ConfigurationError) { evaluator.outcomes }
  end

  def test_model_server_problems
    ask = -> { RagOnRails.embedder.embed_query("x") }
    {
      { base_url: "http://127.0.0.1:1/v1" } => [RagOnRails::ConnectionError, "nothing is running on port 1"],
      # .invalid is reserved and never resolves. .local would go to mDNS on macOS and time out instead.
      { base_url: "http://no-such-host.invalid/v1", allow_external: true } => [RagOnRails::ConnectionError, "`no-such-host.invalid` was not found"],
      { base_url: SERVER.url.sub("/v1", "/slow"), timeout: 0.2 } => [RagOnRails::ConnectionError, "did not answer within 0.2 seconds"],
      { base_url: SERVER.url.sub("/v1", "/loading") } => [RagOnRails::ConnectionError, "still be loading the model"],
      { base_url: SERVER.url.sub("/v1", "/nomodel"), model: "nomic" } => [RagOnRails::ResponseError, "ollama pull nomic"],
      { base_url: SERVER.url.sub("/v1", "/nowhere") } => [RagOnRails::ResponseError, "usually ends in /v1"],
      { base_url: SERVER.url.sub("/v1", "/denied") } => [RagOnRails::ResponseError, "Check `embedding.api_key`"]
    }.each do |settings, (error, text)|
      use_config(embedding: settings)
      assert_match text, error_text(error, &ask)
    end

    use_config(rerank: { base_url: SERVER.url.sub("/v1", "/nowhere") })
    assert_match "It has no rerank endpoint", error_text(RagOnRails::ResponseError) { RagOnRails.reranker.score("x", ["y"]) }
    use_config(rerank: { base_url: SERVER.url.sub("/v1", "/toolong") })
    assert_match "start it with --ubatch-size 4096 --batch-size 4096", error_text(RagOnRails::ResponseError) { RagOnRails.reranker.score("x", ["y"]) }
  end
end
