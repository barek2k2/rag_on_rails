# frozen_string_literal: true

module RagOnRails
  class Error < StandardError; end

  # The YAML file or a macro option is wrong.
  class ConfigurationError < Error; end

  # The database side is not ready: no pgvector, no migration, wrong vector size.
  class SetupError < Error; end

  # A model server could not be reached, or timed out.
  class ConnectionError < Error; end

  # A model server replied, but not with something usable.
  class ResponseError < Error; end

  # Stored vectors came from a different embedding model than the configured one.
  class StaleIndexError < Error; end
end
