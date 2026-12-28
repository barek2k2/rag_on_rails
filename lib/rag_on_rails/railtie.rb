# frozen_string_literal: true

module RagOnRails
  class Railtie < Rails::Railtie
    config.eager_load_namespaces << RagOnRails

    rake_tasks { load File.expand_path("../tasks/rag_on_rails.rake", __dir__) }
  end
end
