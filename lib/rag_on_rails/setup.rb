# frozen_string_literal: true

module RagOnRails
  # Finds installation problems before they surface as raw database errors.
  module Setup
    TABLE = "rag_chunks"

    module_function

    # Raises SetupError or ConfigurationError with the fix. Remembers success, so
    # only the first question or indexing run pays for the checks.
    def verify!(model = nil)
      verify_database! unless RagOnRails.setup_verified
      RagOnRails.setup_verified = true
      verify_columns!(model) if model
    end

    def verify_database!
      connection = Chunk.connection
      unless connection.adapter_name.match?(/postg/i)
        raise SetupError, "rag_on_rails needs PostgreSQL with pgvector, but this app uses #{connection.adapter_name}. " \
                          "Change the adapter in config/database.yml."
      end
      verify_table!(connection)

      columns = connection.columns(TABLE).index_by(&:name)
      verify_dimensions!(columns["embedding"])
      verify_language!(connection, columns["searchable"])
    end

    def verify_table!(connection)
      return if connection.table_exists?(TABLE)

      unless connection.select_value("SELECT 1 FROM pg_available_extensions WHERE name = 'vector'")
        raise SetupError, "The vector database is not set up: pgvector is not installed on the PostgreSQL server. " \
                          "Install it (https://github.com/pgvector/pgvector#installation), then run: rails db:migrate"
      end
      if migration_file?
        raise SetupError, "The `#{TABLE}` table does not exist because its migration has not been run. Run: rails db:migrate"
      end

      raise SetupError, "rag_on_rails is not installed in this app yet. Run: rails generate rag_on_rails:install && rails db:migrate"
    end

    def verify_dimensions!(column)
      expected = RagOnRails.embedder.dimensions
      actual = column&.sql_type.to_s[/\Avector\((\d+)\)\z/, 1]&.to_i
      raise SetupError, "`#{TABLE}.embedding` is missing or is not a vector column. Was pgvector removed? Roll back and re-run the migration." unless actual
      return if actual == expected

      raise SetupError, "`embedding.dimensions` is #{expected}, but the `#{TABLE}` table stores vectors with #{actual}. " \
                        "Set it back to #{actual}, or resize the column (see \"Changing the embedding model\" in the README)."
    end

    def verify_language!(connection, column)
      language = RagOnRails.config[:retrieval][:keyword_language]
      indexed = column&.default_function.to_s[/to_tsvector\('([^']+)'/, 1]
      return if indexed.nil? || indexed == language

      unless connection.select_value("SELECT 1 FROM pg_ts_config WHERE cfgname = #{connection.quote(language)}")
        raise SetupError, "PostgreSQL has no text search language `#{language}`. Set `retrieval.keyword_language` to `#{indexed}`, " \
                          "which the `#{TABLE}` table was created with."
      end
      raise SetupError, "`retrieval.keyword_language` is `#{language}`, but the `#{TABLE}` table was created with `#{indexed}`, " \
                        "so keyword search would miss matches. Set it to `#{indexed}`, or recreate the table with --language=#{language}."
    end

    def verify_columns!(model)
      missing = model.askable_columns.reject { |name| model.column_names.include?(name.to_s) || model.method_defined?(name) }
      if missing.any?
        raise ConfigurationError, "`askable` in #{model.name} names #{missing.map { |name| "`#{name}`" }.join(', ')}, " \
                                  "but #{model.name} has no such column or method."
      end
      verify_files!(model) if model.askable_files.any?
    end

    def verify_files!(model)
      unless model.respond_to?(:reflect_on_attachment) && defined?(ActiveStorage::Attachment)
        raise ConfigurationError, "`askable files:` in #{model.name} needs Active Storage. Run: rails active_storage:install && rails db:migrate"
      end
      missing = model.askable_files.reject { |name| model.reflect_on_attachment(name) }
      if missing.any?
        raise ConfigurationError, "`askable files:` in #{model.name} names #{missing.map { |name| "`#{name}`" }.join(', ')}, but #{model.name} " \
                                  "has no such attachment. Add `has_many_attached :#{missing.first}` (or has_one_attached) to the model."
      end
      verify_file_columns!
    end

    # Tables created by rag_on_rails 0.1.0 have no columns for attached files.
    def verify_file_columns!
      return if Chunk.file_columns?

      Chunk.reset_column_information
      return if Chunk.file_columns?

      raise SetupError, "Searching attached files needs the columns #{Chunk::FILE_COLUMNS.join(', ')} in `#{TABLE}`, which tables created " \
                        "by rag_on_rails 0.1.0 do not have. Install the table again: see \"Attached files\" in the README."
    end

    def migration_file?
      root = defined?(Rails) && Rails.respond_to?(:root) && Rails.root
      root && Dir[root.join("db/**/*_create_rag_chunks.rb")].any?
    end
  end
end
