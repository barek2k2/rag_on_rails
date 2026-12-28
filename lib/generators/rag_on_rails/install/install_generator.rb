# frozen_string_literal: true

require "rails/generators"
require "rails/generators/active_record"

module RagOnRails
  module Generators
    class InstallGenerator < Rails::Generators::Base
      include ActiveRecord::Generators::Migration

      source_root File.expand_path("templates", __dir__)

      class_option :dimensions, type: :numeric, default: 768, desc: "Vector size of your embedding model"
      class_option :language, type: :string, default: "english", desc: "Postgres text search language"

      def check_database
        adapter = ActiveRecord::Base.connection_db_config.adapter
        return if adapter.to_s.match?(/postg/i)

        raise Thor::Error, "rag_on_rails needs PostgreSQL with pgvector, but this app uses #{adapter}."
      end

      def copy_config
        template "rag_on_rails.yml.tt", "config/rag_on_rails.yml"
        copy_file "rag_eval.yml", "config/rag_eval.yml"
      end

      def copy_migration
        migration_template "create_rag_chunks.rb.tt", "db/migrate/create_rag_chunks.rb"
      end

      def show_next_steps
        say "\nNext: run `rails db:migrate`, start your model servers, then run `rails rag:check`.", :green
      end

      private

      def dimensions = Integer(options[:dimensions])

      def language
        options[:language].tap { |name| raise Thor::Error, "Invalid language: #{name}" unless name.match?(/\A[a-z_]+\z/) }
      end

      def migration_version = "[#{ActiveRecord::Migration.current_version}]"
    end
  end
end
