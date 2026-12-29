# frozen_string_literal: true

require "logger"
require "tmpdir"
require "minitest/autorun"
require "minitest/mock"

ENV["RAILS_ENV"] = "test"
ENV["DATABASE_URL"] ||= "postgresql:///rag_on_rails_test"

require "rails"
require "active_record/railtie"
require "active_job/railtie"
require "active_storage/engine"
require "erb"
require "rag_on_rails"
require_relative "fake_model_server"
require_relative "files"

SERVER = FakeModelServer.new
Minitest.after_run { SERVER.stop }

# A tiny Rails app, so Active Storage behaves as it does in a real one.
APP_ROOT = Dir.mktmpdir("rag_on_rails_app")
Minitest.after_run { FileUtils.rm_rf(APP_ROOT) }
FileUtils.mkdir_p(File.join(APP_ROOT, "config"))
File.write(File.join(APP_ROOT, "config/rag_on_rails.yml"), "# The tests set everything with TestCase#use_config\n")
File.write(File.join(APP_ROOT, "config/storage.yml"), "test:\n  service: Disk\n  root: #{File.join(APP_ROOT, 'storage')}\n")

class TestApp < Rails::Application
  config.root = APP_ROOT
  config.eager_load = false
  config.logger = Logger.new(File::NULL)
  config.active_storage.service = :test
  config.active_job.queue_adapter = :test
  config.secret_key_base = "test"
end
Rails.application.initialize!

ActiveRecord::Base.logger = Logger.new(File::NULL)
ActiveJob::Base.logger = Logger.new(File::NULL)
ActiveRecord::Base.establish_connection(ENV.fetch("DATABASE_URL"))
ActiveJob::Base.queue_adapter = :test
ActiveRecord::Migration.verbose = false

# Runs the real migration template, so the tests cover what users get.
template = File.read(File.expand_path("../lib/generators/rag_on_rails/install/templates/create_rag_chunks.rb.tt", __dir__))
values = { migration_version: "[#{ActiveRecord::Migration.current_version}]", dimensions: FakeModelServer::DIMENSIONS,
          language: "english" }
eval(ERB.new(template).result_with_hash(values)) # rubocop:disable Security/Eval
require Dir[File.join(Gem.loaded_specs["activestorage"].full_gem_path, "db/migrate/*_create_active_storage_tables.rb")].first

ActiveRecord::Schema.define do
  drop_table :rag_chunks, if_exists: true
  %i[active_storage_variant_records active_storage_attachments active_storage_blobs].each { |table| drop_table table, if_exists: true }
  %i[policies accounts notes manuals].each { |table| drop_table table, if_exists: true, force: :cascade }
  create_table(:accounts) { |t| t.string :name }
  create_table(:policies) { |t| t.references :account; t.string :title; t.text :body; t.text :summary; t.string :country; t.integer :views, default: 0 }
  create_table(:notes, id: :uuid) { |t| t.text :text }
  create_table(:manuals) { |t| t.string :name; t.text :notes; t.integer :views, default: 0 }
end
CreateRagChunks.new.migrate(:up)
CreateActiveStorageTables.new.migrate(:up)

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

class Manual < ActiveRecord::Base
  has_many_attached :files
  has_one_attached :cover
  askable :notes, files: %i[files cover], context: :name
end

class TestCase < Minitest::Test
  include ActiveJob::TestHelper

  def before_setup
    super
    SERVER.reset
    RagOnRails.enqueue = nil
    [RagOnRails::Chunk, ActiveStorage::Attachment, ActiveStorage::Blob, Policy, Note, Account, Manual].each(&:delete_all)
    use_config
  end

  def use_config(overrides = {})
    base = {
      embedding: { base_url: SERVER.url, model: "fake-embed", dimensions: FakeModelServer::DIMENSIONS, query_prefix: "q: ", document_prefix: "d: " },
      reasoning: { base_url: SERVER.url }, rerank: { base_url: SERVER.url },
      indexing: { async: false }
    }
    RagOnRails.config = RagOnRails::Configuration.new(base.deep_merge(overrides))
  end
end
