# frozen_string_literal: true

require_relative "lib/rag_on_rails/version"

Gem::Specification.new do |spec|
  spec.name = "rag_on_rails"
  spec.version = RagOnRails::VERSION
  spec.authors = ["MD Abdul Barek, PhD"]
  spec.email = ["barek2k2@gmail.com"] # optional, shown publicly on RubyGems
  spec.summary = "Ask questions about Active Record text columns and attached files, and get answers with citations"
  spec.description = "Local-first RAG for Rails: hybrid search in Postgres over text columns and Active Storage files (PDF, Word, PowerPoint, Excel and more), reranking, adaptive retrieval and cited answers, using your own model servers."
  spec.homepage = "https://github.com/barek2k2/rag_on_rails"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.2"
  spec.metadata["rubygems_mfa_required"] = "true"
  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["changelog_uri"] = "#{spec.homepage}/blob/main/CHANGELOG.md"
  spec.metadata["bug_tracker_uri"] = "#{spec.homepage}/issues"

  spec.files = Dir["lib/**/*", "README.md", "CHANGELOG.md", "LICENSE.txt"]
  spec.require_paths = ["lib"]

  spec.add_dependency "activejob", ">= 7.1", "< 9"
  spec.add_dependency "activerecord", ">= 7.1", "< 9"
  spec.add_dependency "neighbor", ">= 0.5", "< 2"
  spec.add_dependency "pg", ">= 1.5", "< 2"
  spec.add_dependency "railties", ">= 7.1", "< 9"
end
