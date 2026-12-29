# frozen_string_literal: true

require "test_helper"
require "tempfile"

class InlineNote < ActiveRecord::Base
  self.table_name = "notes"
  askable :text, index: :inline
end

class ManualNote < ActiveRecord::Base
  self.table_name = "notes"
  askable :text, index: false
end

class QueuedManual < ActiveRecord::Base
  self.table_name = "manuals"
  has_many_attached :files
  askable :notes, files: [:files], index: :async, queue: :rag_files
end

# Kept out of rag:check's model list, which other tests compare.
%w[InlineNote ManualNote QueuedManual].each { |name| RagOnRails.model_names.delete(name) }

# askable index: :async | :inline | false, queue:, and RagOnRails.indexing blocks.
class IndexModesTest < TestCase
  Chunk = RagOnRails::Chunk

  def chunks_for(model) = Chunk.where(record_type: model.name)
  def upload(filename, bytes) = { io: StringIO.new(bytes), filename: filename }

  def test_inline_model_indexes_inside_the_save_whatever_the_config_says
    use_config(indexing: { async: true })
    note = nil
    assert_no_enqueued_jobs { note = InlineNote.create!(text: "Refunds take 30 days.") }
    assert_equal 1, chunks_for(InlineNote).where(record_id: note.id).count
    assert_equal :inline, RagOnRails::Model.mode_for(InlineNote)
  end

  def test_manual_model_is_only_indexed_when_asked
    use_config(indexing: { async: true })
    note = nil
    assert_no_enqueued_jobs { note = ManualNote.create!(text: "Refunds take 30 days.") }
    note.update!(text: "Refunds take 14 days.")
    assert_equal 0, chunks_for(ManualNote).count

    assert_equal 1, ManualNote.index_askable!
    assert_equal ["Refunds take 14 days."], chunks_for(ManualNote).pluck(:content)

    note.destroy # removing passages never waits
    assert_equal 0, chunks_for(ManualNote).count
  end

  def test_async_model_uses_its_own_queue_for_records_and_files
    use_config(indexing: { async: false, queue: "default" })
    manual = nil
    assert_enqueued_with(job: RagOnRails::IndexJob, queue: "rag_files") do
      manual = QueuedManual.create!(name: "Guide", notes: "Open daily.")
    end
    assert_equal [["QueuedManual", manual.id]], enqueued_jobs.map { |job| job[:args] }
    perform_enqueued_jobs
    assert_equal 1, chunks_for(QueuedManual).count

    assert_enqueued_with(job: RagOnRails::IndexJob, queue: "rag_files") { manual.files.attach(upload("a.txt", "Refunds take 30 days.")) }

    # Models without queue: use indexing.queue.
    use_config(indexing: { async: true, queue: "ai" })
    assert_enqueued_with(job: RagOnRails::IndexJob, queue: "ai") { Policy.create!(body: "refund") }
  end

  def test_indexing_block_overrides_every_model
    RagOnRails.indexing(false) do
      Policy.create!(body: "Refunds take 30 days.")
      InlineNote.create!(text: "Shipping is free.")
    end
    assert_equal 0, Chunk.count

    use_config(indexing: { async: true })
    RagOnRails.indexing(:inline) do
      assert_no_enqueued_jobs do
        QueuedManual.create!(name: "Guide", notes: "Open daily.")
        Policy.create!(body: "Warranty is one year.")
      end
    end
    assert_equal 2, Chunk.count

    use_config(indexing: { async: false })
    assert_enqueued_jobs(1) { RagOnRails.indexing(:async) { InlineNote.create!(text: "x") } }
  end

  def test_indexing_block_nests_and_restores
    RagOnRails.indexing(false) do
      RagOnRails.indexing(:inline) { assert_equal :inline, RagOnRails::Model.mode_for(Policy) }
      assert_equal false, RagOnRails::Model.mode_for(Policy)
    end
    assert_nil RagOnRails.indexing_override

    assert_raises(RuntimeError) { RagOnRails.indexing(false) { raise "boom" } }
    assert_nil RagOnRails.indexing_override
  end

  def test_the_mode_is_taken_when_the_record_is_saved
    # The transaction commits after the block has ended; the block still applies.
    Policy.transaction do
      RagOnRails.indexing(false) { Policy.create!(body: "Refunds take 30 days.") }
    end
    assert_equal 0, Chunk.count

    Policy.transaction { Policy.create!(body: "Shipping is free.") }
    assert_equal 1, Chunk.count
  end

  def test_mistakes_are_caught_when_the_class_loads
    model = -> (**options) { Class.new(ActiveRecord::Base) { self.table_name = "notes"; askable :text, **options } }
    assert_match "askable index: must be :async, :inline or false, not :sometimes", assert_raises(RagOnRails::ConfigurationError) { model.(index: :sometimes) }.message
    assert_match "askable index: must be :async, :inline or false, not true", assert_raises(RagOnRails::ConfigurationError) { model.(index: true) }.message
    assert_match "queue: only applies to index: :async, but index is :inline", assert_raises(RagOnRails::ConfigurationError) { model.(index: :inline, queue: :x) }.message
    assert_match "queue: must be a queue name", assert_raises(RagOnRails::ConfigurationError) { model.(queue: 5) }.message
    assert_match "RagOnRails.indexing must be :async, :inline or false", assert_raises(RagOnRails::ConfigurationError) { RagOnRails.indexing(:later) {} }.message
    assert_equal "rag_files", model.(queue: :rag_files).askable_queue # follows indexing.async, queue applies when async
  end

  def test_rag_check_shows_each_models_mode
    RagOnRails.model_names.merge(%w[ManualNote QueuedManual])
    use_config(indexing: { async: false })
    checks = RagOnRails::HealthCheck.new.call.index_by(&:name)
    assert_equal "0 of 0 records indexed; index: false (only rails rag:index indexes it)", checks["ManualNote"].message
    assert_equal "0 of 0 records indexed, 0 of 0 attached files; index: async on queue `rag_files`", checks["QueuedManual"].message
    assert_equal "0 of 0 records indexed; index: inline", checks["Policy"].message
    assert_equal "Active Job `test` adapter, queue `rag_files`", checks["jobs"].message
  ensure
    %w[ManualNote QueuedManual].each { |name| RagOnRails.model_names.delete(name) }
  end
  def test_app_wide_mode
    use_config(indexing: { mode: false })
    assert_no_enqueued_jobs { Policy.create!(body: "Refunds take 30 days.") }
    assert_equal 0, Chunk.count
    InlineNote.create!(text: "Shipping is free.") # a model's index: wins over the app's mode
    assert_equal 1, Chunk.count

    use_config(indexing: { mode: "inline" })
    Policy.create!(body: "Warranty is one year.")
    assert_equal 2, Chunk.count

    use_config(indexing: { mode: "async", queue: "ai" })
    assert_enqueued_with(job: RagOnRails::IndexJob, queue: "ai") { Policy.create!(body: "x") }

    error = assert_raises(RagOnRails::ConfigurationError) { use_config(indexing: { mode: "later" }) }
    assert_equal "`indexing.mode` is \"later\", expected one of: async, inline, false", error.message
  end

  def test_mode_and_the_older_async_setting
    assert_equal :async, RagOnRails::Configuration.new.index_mode
    assert_equal :inline, RagOnRails::Configuration.new(indexing: { async: false }).index_mode
    assert_equal false, RagOnRails::Configuration.new(indexing: { mode: false, async: true }).index_mode # mode wins

    # The newest setting wins when overriding.
    config = RagOnRails::Configuration.new(indexing: { mode: "async" })
    assert_equal :inline, config.merge(indexing: { async: false }).index_mode
    assert_equal false, config.merge(indexing: { mode: false }).index_mode

    # In the YAML file, an environment's async: beats a shared mode:.
    Tempfile.create(["rag_on_rails", ".yml"]) do |file|
      file.write("indexing:\n  mode: async\ntest:\n  indexing:\n    async: false\nproduction:\n  indexing:\n    mode: false\n")
      file.flush
      assert_equal :inline, RagOnRails::Configuration.load(file.path, env: "test").index_mode
      assert_equal false, RagOnRails::Configuration.load(file.path, env: "production").index_mode
      assert_equal :async, RagOnRails::Configuration.load(file.path, env: "development").index_mode
    end
  end
end
