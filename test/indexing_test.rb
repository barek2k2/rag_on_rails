# frozen_string_literal: true

require "test_helper"

class IndexingTest < TestCase
  Chunk = RagOnRails::Chunk

  def test_embeds_context_and_prefix_and_reindexes_only_on_change
    policy = Policy.create!(title: "Refunds", body: "Within 30 days.")
    assert_equal ["d: Refunds\nWithin 30 days."], SERVER.calls("/embeddings").last["input"]

    SERVER.reset
    policy.update!(views: 5)
    policy.index_askable!
    assert_empty SERVER.calls("/embeddings")

    policy.update!(title: "Returns")
    assert_equal "Returns", Chunk.sole.context
    policy.update!(body: "")
    assert_equal 0, Chunk.count
  end

  def test_saving_twice_in_one_transaction_still_indexes
    policy = Policy.create!(body: "Old refund")
    Policy.transaction do
      policy.update!(body: "New refund")
      policy.update!(views: 9)
    end
    assert_equal "New refund", Chunk.sole.content
  end

  def test_rollback_and_destroy
    Policy.transaction { Policy.create!(body: "refund"); raise ActiveRecord::Rollback }
    assert_equal 0, Chunk.count

    policy = Policy.create!(body: "refund")
    policy.destroy!
    assert_equal 0, Chunk.count

    Policy.create!(body: "refund")
    Policy.delete_all
    assert_equal 1, Policy.prune_askable!
  end

  def test_async_job
    use_config(indexing: { async: true, queue: "ai" })
    policy = nil
    assert_enqueued_with(job: RagOnRails::IndexJob, queue: "ai") { policy = Policy.create!(body: "refund") }
    assert_equal 0, Chunk.count
    perform_enqueued_jobs
    assert_equal 1, Chunk.count

    Policy.delete_all
    RagOnRails::IndexJob.perform_now("Policy", policy.id)
    assert_equal 0, Chunk.count
  end

  def test_skips_a_write_based_on_outdated_text
    policy = Policy.create!(body: "refund one")
    outdated = Policy.find(policy.id)
    Policy.where(id: policy.id).update_all(body: "refund two")
    outdated.body = "refund zero"
    assert_equal 0, RagOnRails::Indexer.new(outdated).call
    assert_equal "refund one", Chunk.sole.content
  end

  def test_paragraph_chunks_are_exact_slices_within_the_limit
    text = "First para.\nStill first.\n\nSecond para is here.\n\n#{'Long sentence number one. ' * 20}\n\n#{'x' * 250}"
    chunks = RagOnRails::Chunkers::Paragraph.new(max_chars: 100).call(text)
    assert chunks.all? { |chunk| chunk.length <= 100 && text.include?(chunk) }
    assert chunks.first.start_with?("First para.\nStill first.\n\nSecond para is here.")
    assert_equal text.gsub(/\s/, ""), chunks.join.gsub(/\s/, "")
  end

  def test_windows_line_endings_split_at_the_same_places
    text = "First topic is refunds. It has two sentences.\n\nSecond topic is shipping. It also has two.\n\nThird one."
    assert_equal 3, RagOnRails::Splitter.paragraphs(text.gsub("\n", "\r\n")).size
    chunker = RagOnRails::Chunkers::Paragraph.new(max_chars: 60)
    assert_equal chunker.call(text), chunker.call(text.gsub("\n", "\r\n")).map { |chunk| chunk.gsub("\r\n", "\n") }
  end

  def test_semantic_chunks_split_where_the_topic_changes
    use_config(chunking: { strategy: "semantic", min_chars: 40 })
    text = "Refunds take five days. Refunds go to you. Refund by money. Delivery is quick. Shipping is free. Delivery on Monday."
    assert_equal ["Refunds take five days. Refunds go to you. Refund by money.", "Delivery is quick. Shipping is free. Delivery on Monday."],
                 RagOnRails.chunker.call(text)
  end

  def test_schema_can_be_dumped
    io = StringIO.new
    source = ActiveRecord::Base.respond_to?(:connection_pool) && ActiveRecord.version >= Gem::Version.new("7.2") ? ActiveRecord::Base.connection_pool : ActiveRecord::Base.connection
    ActiveRecord::SchemaDumper.dump(source, io)
    assert_match(/t\.vector "embedding", limit: #{FakeModelServer::DIMENSIONS}/, io.string)
    assert_match(/t\.virtual "searchable", type: :tsvector/, io.string)
  end
end
