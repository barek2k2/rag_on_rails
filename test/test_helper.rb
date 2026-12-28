# frozen_string_literal: true

require "logger"
require "minitest/autorun"
require "minitest/mock"
require "active_record"
require "active_job"
require "erb"
require "rag_on_rails"
require_relative "fake_model_server"

SERVER = FakeModelServer.new
Minitest.after_run { SERVER.stop }

ActiveRecord::Base.logger = Logger.new(File::NULL)
ActiveJob::Base.logger = Logger.new(File::NULL)
ActiveRecord::Base.establish_connection(ENV.fetch("DATABASE_URL", "postgresql:///rag_on_rails_test"))
ActiveJob::Base.queue_adapter = :test
ActiveRecord::Migration.verbose = false

# Runs the real migration template, so the tests cover what users get.
template = File.read(File.expand_path("../lib/generators/rag_on_rails/install/templates/create_rag_chunks.rb.tt", __dir__))
migration_version = "[#{ActiveRecord::Migration.current_version}]"
dimensions = FakeModelServer::DIMENSIONS
language = "english"
eval(ERB.new(template).result(binding)) # rubocop:disable Security/Eval

ActiveRecord::Schema.define do
  drop_table :rag_chunks, if_exists: true
  %i[policies accounts notes].each { |table| drop_table table, if_exists: true, force: :cascade }
  create_table(:accounts) { |t| t.string :name }
  create_table(:policies) { |t| t.references :account; t.string :title; t.text :body; t.text :summary; t.string :country; t.integer :views, default: 0 }
  create_table(:notes, id: :uuid) { |t| t.text :text }
end
CreateRagChunks.new.migrate(:up)

class Account < ActiveRecord::Base
  has_many :policies
end

class Policy < ActiveRecord::Base
  belongs_to :account, optional: true
  askable :body, :summary, context: :title
end

class Note < ActiveRecord::Base
  askable :text
end

class TestCase < Minitest::Test
  include ActiveJob::TestHelper

  def before_setup
    super
    SERVER.reset
    [RagOnRails::Chunk, Policy, Note, Account].each(&:delete_all)
    use_config
  end

  def use_config(overrides = {})
    base = {
      embedding: { base_url: SERVER.url, model: "fake-embed", dimensions: FakeModelServer::DIMENSIONS, query_prefix: "q: ", document_prefix: "d: " },
      reasoning: { base_url: SERVER.url }, rerank: { base_url: SERVER.url }, indexing: { async: false }
    }
    RagOnRails.config = RagOnRails::Configuration.new(base.deep_merge(overrides))
  end
end
