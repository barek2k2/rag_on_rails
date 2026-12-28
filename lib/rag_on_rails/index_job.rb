# frozen_string_literal: true

require "active_job"

module RagOnRails
  class IndexJob < ActiveJob::Base
    queue_as { RagOnRails.config[:indexing][:queue] }
    retry_on ConnectionError, wait: 30.seconds, attempts: 5

    # Takes a name and an id rather than the record, so a record deleted before
    # the job runs is cleaned up instead of raising.
    def perform(model_name, id)
      Setup.verify!
      model = model_name.constantize
      record = model.unscoped.find_by(model.primary_key => id)
      record ? Indexer.new(record).call : Indexer.chunks_for(model, id).delete_all
    end
  end
end
