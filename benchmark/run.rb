# frozen_string_literal: true

# Runs the benchmark against real model servers and writes one JSON line per question.
#
#   bundle exec ruby benchmark/run.rb            # both sets
#   bundle exec ruby benchmark/run.rb hard       # one set
#   bundle exec ruby benchmark/report.rb         # metrics from the results
#
# It uses its own database (DATABASE_URL, default postgresql:///rag_on_rails_benchmark), which it
# creates if needed and wipes on every run. See benchmark/README.md.
require "bundler/setup"
require "erb"
require "fileutils"
require "json"
require "logger"
require "tmpdir"
require "yaml"

ENV["RAILS_ENV"] = "production" # only to keep Rails quiet; nothing here is an app's production
ENV["DATABASE_URL"] ||= "postgresql:///rag_on_rails_benchmark"

require "rails"
require "active_record/railtie"
require "active_job/railtie"
require "active_storage/engine"
require "rag_on_rails"

DIR = __dir__
SETS = ARGV.empty? ? %w[standard hard] : ARGV
unknown = SETS.reject { |set| File.exist?(File.join(DIR, "questions", "#{set}.yml")) }
abort "Unknown question set: #{unknown.join(", ")}. Use standard, hard or both." if unknown.any?
DOCUMENTS = {
  "gym" => ["Gym membership FAQ", "Membership questions for Ridgeline Fitness Club.", "1_simple_gym_membership_faq.pdf"],
  "handbook" => ["Employee handbook", "Bluepine Labs rules for employees.", "2_medium_employee_handbook.docx"],
  "contract" => ["Cloud service agreement", "Corvane Cloud master service agreement.", "3_complex_cloud_service_agreement.pdf"]
}.freeze

# A throwaway Rails app, so Active Storage and the gem behave as they do in a real one.
APP_ROOT = Dir.mktmpdir("rag_on_rails_benchmark")
at_exit { FileUtils.rm_rf(APP_ROOT) }
FileUtils.mkdir_p(File.join(APP_ROOT, "config"))
FileUtils.cp(File.join(DIR, "config.yml"), File.join(APP_ROOT, "config/rag_on_rails.yml"))
File.write(File.join(APP_ROOT, "config/storage.yml"), "local:\n  service: Disk\n  root: #{File.join(APP_ROOT, 'storage')}\n")

class BenchmarkApp < Rails::Application
  config.root = APP_ROOT
  config.eager_load = false
  config.logger = Logger.new(File::NULL)
  config.active_storage.service = :local
  config.active_job.queue_adapter = :inline
  config.secret_key_base = "benchmark"
end

begin
  ActiveRecord::Base.establish_connection(ENV.fetch("DATABASE_URL"))
  ActiveRecord::Base.connection.verify!
rescue ActiveRecord::NoDatabaseError
  ActiveRecord::Tasks::DatabaseTasks.create(ActiveRecord::Base.connection_db_config)
end
Rails.application.initialize!
ActiveRecord::Base.establish_connection(ENV.fetch("DATABASE_URL"))
ActiveRecord::Base.logger = nil
ActiveRecord::Migration.verbose = false

# The gem's own migration template, so the benchmark covers what users get.
template = File.read(File.expand_path("../lib/generators/rag_on_rails/install/templates/create_rag_chunks.rb.tt", DIR))
values = { migration_version: "[#{ActiveRecord::Migration.current_version}]", dimensions: RagOnRails.config[:embedding][:dimensions],
          language: RagOnRails.config[:retrieval][:keyword_language] }
eval(ERB.new(template).result_with_hash(values)) # rubocop:disable Security/Eval
require Dir[File.join(Gem.loaded_specs["activestorage"].full_gem_path, "db/migrate/*_create_active_storage_tables.rb")].first

ActiveRecord::Schema.define do
  %i[rag_chunks active_storage_variant_records active_storage_attachments active_storage_blobs benchmark_records].each do |table|
    drop_table table, if_exists: true, force: :cascade
  end
  create_table(:benchmark_records) { |t| t.string :title; t.text :body }
end
CreateRagChunks.new.migrate(:up)
CreateActiveStorageTables.new.migrate(:up)

class BenchmarkRecord < ActiveRecord::Base
  has_many_attached :files
  askable :body, files: [:files], context: :title
end

failed = RagOnRails::HealthCheck.new.call.reject { |check| check.ok || check.name == "BenchmarkRecord" }
abort failed.map { |check| "FAIL #{check.name}: #{check.message}" }.join("\n") if failed.any?

puts "Indexing..."
DOCUMENTS.each_value do |title, body, file|
  record = BenchmarkRecord.create!(title: title, body: body)
  record.files.attach(io: File.open(File.join(DIR, "documents", file)), filename: file)
  RagOnRails::Indexer.new(record.reload).call
end
YAML.load_file(File.join(DIR, "distractors.yml")).each do |row|
  RagOnRails::Indexer.new(BenchmarkRecord.create!(title: row["title"], body: row["body"])).call
end
puts "#{RagOnRails::Chunk.count} passages indexed"

def norm(text) = text.to_s.squish.downcase.tr("’", "'")
def contains?(text, phrase) = norm(text).include?(norm(phrase))
def rank_of(candidates, evidence) = candidates.index { |c| contains?(c.chunk.content, evidence) }&.+(1)

def correct?(question, result)
  return !result.answered? unless question["answer"]
  return false unless result.answered?
  return false if Array(question["reject"]).any? { |phrase| contains?(result.answer, phrase) }

  question["answer"].all? { |group| group.any? { |phrase| contains?(result.answer, phrase) } }
end

base = RagOnRails.config
FileUtils.mkdir_p(File.join(DIR, "results"))
SETS.each do |set|
  questions = YAML.load_file(File.join(DIR, "questions", "#{set}.yml"))
  path = File.join(DIR, "results", "#{set}.jsonl")
  File.open(path, "w") do |out|
    questions.each_with_index do |question, i|
      text = question["question"]
      row = { set: set, i: i, category: question["category"], document: question["document"], question: text,
              answerable: !question["answer"].nil? }
      begin
        if (evidence = question["evidence"])
          reranked = BenchmarkRecord.askable_search(text)
          row.merge!(rerank_rank: rank_of(reranked.candidates, evidence), in_context: !rank_of(reranked.kept, evidence).nil?,
                     context_size: reranked.kept.size)
          RagOnRails.config = base.merge(rerank: { enabled: false })
          fused = BenchmarkRecord.askable_search(text)
          row.merge!(rrf_rank: rank_of(fused.candidates, evidence), rrf_in_context: !rank_of(fused.kept, evidence).nil?)
          RagOnRails.config = base
        end
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        result = BenchmarkRecord.ask(text)
        row[:seconds] = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round(2)
        row.merge!(answered: result.answered?, answer: result.answer.squish, correct: correct?(question, result))
        row[:cited_evidence] = result.citations.any? { |c| contains?(c.passage, evidence) } if evidence
      rescue StandardError => e
        row[:error] = "#{e.class}: #{e.message[0, 300]}"
      ensure
        RagOnRails.config = base
      end
      out.puts(row.to_json)
      out.flush
      status = row[:error] ? "ERROR #{row[:error]}" : (row[:correct] ? "ok" : "WRONG: #{row[:answer][0, 80]}")
      puts format("%-8s %3d/%d  %-16s %s", set, i + 1, questions.size, question["category"], status)
    end
  end
  puts "Wrote #{path}"
end

meta = {
  date: Time.now.utc.strftime("%Y-%m-%d"), gem: RagOnRails::VERSION, ruby: RUBY_VERSION, rails: Rails.version,
  embedding: base[:embedding][:model], rerank: base[:rerank][:model], reasoning: base[:reasoning][:model],
  machine: RUBY_PLATFORM, sets: SETS
}
File.write(File.join(DIR, "results", "meta.json"), JSON.pretty_generate(meta) + "\n")
