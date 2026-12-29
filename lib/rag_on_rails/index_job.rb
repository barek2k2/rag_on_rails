# frozen_string_literal: true

require "active_job"

module RagOnRails
  class IndexJob < ActiveJob::Base
    queue_as { RagOnRails.config[:indexing][:queue] }
    retry_on ConnectionError, wait: 30.seconds, attempts: 5
    # An attached file may still be uploading when the job starts.
    retry_on FileMissingError, wait: 10.seconds, attempts: 5

    # Takes a name and an id rather than the record, so a record deleted before
    # the job runs is cleaned up instead of raising.
    def perform(model_name, id) = self.class.index(model_name, id)

    # Also behind RagOnRails.index_record, for job runners other than Active Job.
    # askable_model accepts only askable Active Record models, whatever name a queue holds.
    def self.index(model_name, id)
      Setup.verify!
      model = RagOnRails.askable_model(model_name)
      record = model.unscoped.find_by(model.primary_key => id)
      record ? Indexer.new(record, retry_missing_files: true).call : Indexer.chunks_for(model, id).delete_all
    end
  end
end
