# frozen_string_literal: true

require "test_helper"
require "rails/generators"
require "rails/generators/test_case"
require "generators/rag_on_rails/install/install_generator"

class InstallGeneratorTest < Rails::Generators::TestCase
  tests RagOnRails::Generators::InstallGenerator
  destination File.expand_path("../tmp/generator", __dir__)
  setup :prepare_destination
  teardown { FileUtils.rm_rf(destination_root) }

  def test_writes_config_eval_file_and_migration
    run_generator

    assert_file "config/rag_on_rails.yml" do |yaml|
      assert_match(/^  dimensions: 768\b/, yaml)
      assert_match(/^  keyword_language: english\b/, yaml)
      assert_match(/^  activation: sigmoid\b/, yaml)
      assert_match('# api_key: <%= ENV["REASONING_API_KEY"] %>', yaml)
    end
    assert_file "config/rag_eval.yml"
    assert_migration "db/migrate/create_rag_chunks.rb" do |migration|
      assert_match(/ActiveRecord::Migration\[\d+\.\d+\]/, migration)
      assert_match "t.vector :embedding, limit: 768", migration
      assert_match "to_tsvector('english'::regconfig", migration
    end
  end

  def test_dimensions_and_language_reach_both_files
    run_generator %w[--dimensions=1024 --language=german]

    assert_file("config/rag_on_rails.yml") { |yaml| assert_match(/^  dimensions: 1024\b/, yaml) }
    assert_file("config/rag_on_rails.yml") { |yaml| assert_match(/^  keyword_language: german\b/, yaml) }
    assert_migration "db/migrate/create_rag_chunks.rb" do |migration|
      assert_match "limit: 1024", migration
      assert_match "to_tsvector('german'::regconfig", migration
    end
  end

  def test_generated_config_is_valid
    run_generator

    config = RagOnRails::Configuration.load(File.join(destination_root, "config/rag_on_rails.yml"), env: "development")
    assert_equal 768, config[:embedding][:dimensions]
    assert_equal "sigmoid", config[:rerank][:activation]
    assert_equal "http://localhost:8081/v1", config[:rerank][:base_url]
  end

  def test_refuses_a_database_that_is_not_postgres
    ActiveRecord::Base.stub(:connection_db_config, Struct.new(:adapter).new("sqlite3")) do
      error = assert_raises(Thor::Error) { generator.check_database }
      assert_match "needs PostgreSQL with pgvector, but this app uses sqlite3", error.message
    end
  end

  def test_rejects_a_language_that_could_break_the_sql
    error = assert_raises(Thor::Error) { generator([], language: "english'); DROP TABLE x; --").send(:language) }
    assert_match "Invalid language", error.message
  end
end
