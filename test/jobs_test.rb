# frozen_string_literal: true

require "test_helper"

# Where indexing runs: Active Job, another job runner, inside the save, or only by rag:index.
class JobsTest < TestCase
  Chunk = RagOnRails::Chunk

  def logged
    log = StringIO.new
    RagOnRails.stub(:logger, Logger.new(log)) { yield }
    log.string
  end

  def jobs_check = RagOnRails::HealthCheck.new.send(:check, "jobs") { RagOnRails::HealthCheck.new.send(:jobs) }

  # IndexJob.set(queue: ...) returns this; perform_later behaves as given.
  def failing_queue(behaviour) = Object.new.tap { |queue| queue.define_singleton_method(:perform_later) { |*| behaviour.call } }

  def test_a_custom_job_runner
    use_config(indexing: { async: true, queue: "ai" })
    queued = []
    RagOnRails.enqueue = ->(model_name, id, queue) { queued << [model_name, id, queue] }

    policy = Policy.create!(body: "Refunds take 30 days.")
    assert_equal [["Policy", policy.id, "ai"]], queued
    assert_no_enqueued_jobs
    assert_equal 0, Chunk.count

    # What the runner's worker does.
    RagOnRails.index_record("Policy", policy.id)
    assert_equal 1, Chunk.count
    policy.destroy
    RagOnRails.index_record("Policy", policy.id)
    assert_equal 0, Chunk.count

    # A hook that ignores queues still works.
    two = []
    RagOnRails.enqueue = ->(model_name, id) { two << [model_name, id] }
    policy = Policy.create!(body: "x")
    assert_equal [["Policy", policy.id]], two

    assert_match "There is no model called `Kernel::Evil`", assert_raises(RagOnRails::ConfigurationError) { RagOnRails.index_record("Kernel::Evil", 1) }.message
    assert_match "`Account` is not askable", assert_raises(RagOnRails::ConfigurationError) { RagOnRails.index_record("Account", 1) }.message
  end

  def test_a_queue_that_is_down_does_not_fail_the_save
    use_config(indexing: { async: true })
    down = failing_queue(-> { raise Errno::ECONNREFUSED, "Redis" })
    log = logged do
      RagOnRails::IndexJob.stub(:set, down) { assert Policy.create!(body: "Refunds take 30 days.").persisted? }
    end
    assert_match(/Policy#\d+ was saved but not indexed. Its indexing job could not be queued \(Errno::ECONNREFUSED/, log)
    assert_match 'rails "rag:index[Policy]"', log

    # Rails 7.1+ returns false instead when the adapter refuses the job.
    log = logged { RagOnRails::IndexJob.stub(:set, failing_queue(-> { false })) { Policy.create!(body: "x") } }
    assert_match "Its indexing job could not be queued.", log

    RagOnRails.enqueue = ->(*) { raise "worker down" }
    log = logged { assert Policy.create!(body: "y").persisted? }
    assert_match "Its indexing job could not be queued (RuntimeError: worker down)", log
  end

  def test_rag_check_reports_where_indexing_runs
    assert_equal "no model indexes in a background job (index: :inline or false, or indexing.mode: inline or false)", jobs_check.message

    use_config(indexing: { async: true, queue: "ai" })
    assert_equal "Active Job `test` adapter, queue `ai`", jobs_check.message

    RagOnRails::IndexJob.stub(:queue_adapter_name, "async") do
      check = jobs_check
      assert check.ok
      assert_match "inside the app process: fine in development, not in production", check.message

      Rails.stub(:env, ActiveSupport::EnvironmentInquirer.new("production")) do
        check = jobs_check
        refute check.ok
        assert_match "loses queued jobs on a restart or deploy. Set config.active_job.queue_adapter", check.message
      end
    end

    RagOnRails.enqueue = ->(*) {}
    assert_equal "indexing goes to RagOnRails.enqueue, queue `ai`", jobs_check.message
  end
end
