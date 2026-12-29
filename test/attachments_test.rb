# frozen_string_literal: true

require "test_helper"

class AttachmentsTest < TestCase
  include TestFiles
  Chunk = RagOnRails::Chunk

  def upload(filename, bytes, content_type = nil) = { io: StringIO.new(bytes), filename: filename, content_type: content_type }.compact
  def file_chunks(record, name = "files") = Chunk.where(record_id: record.id.to_s, column_name: name).order(Arel.sql("attachment_id::bigint, position"))
  def embedded = SERVER.calls("/embeddings").flat_map { |body| body["input"] }

  def test_indexes_attached_files_and_cites_file_and_page
    manual = Manual.create!(name: "Store guide", notes: "Open every day.",
                            files: [upload("guide.pdf", pdf("Refunds are paid within 30 days.", "Shipping is free over 50 dollars.")),
                                    upload("help.txt", "Passwords are reset by email.")])

    assert_equal [["guide.pdf", "page 1"], ["guide.pdf", "page 2"], ["help.txt", nil]], file_chunks(manual).pluck(:filename, :location)
    assert_equal "Store guide - guide.pdf, page 1", file_chunks(manual).first.context

    result = Manual.ask("When are refunds paid?")
    citation = result.citations.first
    assert_equal [manual], result.records
    assert_equal :files, citation.column
    assert_equal ["guide.pdf", "page 1", "Refunds are paid within 30 days."], [citation.filename, citation.location, citation.passage]
    assert citation.file?
    assert_equal manual.files.find { |file| file.filename.to_s == "guide.pdf" }, citation.attachment
    assert_match(/guide\.pdf p1 .* kept/, result.explain.to_s)
  end

  def test_columns_and_files_can_be_asked_separately
    manual = Manual.create!(name: "Guide", notes: "Refunds are handled by the front desk.",
                            files: [upload("refunds.txt", "Refunds are paid within 30 days.")])
    assert_equal %i[notes], Manual.askable_search("refunds", columns: :notes).kept.map(&:column).uniq
    assert_equal %i[files], Manual.askable_search("refunds", columns: :files).kept.map(&:column).uniq
    refute_predicate Manual.ask("refunds", columns: :notes).citations.first, :file?
    assert_equal [manual], Manual.ask("refunds", columns: %i[files cover]).records
  end

  def test_attaching_replacing_and_removing_files_update_only_those_files
    manual = Manual.create!(name: "Guide", files: [upload("a.txt", "Refunds take 30 days.")])
    SERVER.reset

    manual.files.attach(upload("b.txt", "Shipping is free."))
    assert_equal ["a.txt", "b.txt"], file_chunks(manual).pluck(:filename).sort
    assert_equal ["d: Guide - b.txt\nShipping is free."], embedded # a.txt was not read again

    manual.files.find { |file| file.filename.to_s == "a.txt" }.purge
    assert_equal ["b.txt"], file_chunks(manual).pluck(:filename)

    manual.cover.attach(upload("cover.txt", "Summer sale in June."))
    assert_equal ["cover.txt"], file_chunks(manual, "cover").pluck(:filename)
    manual.cover.attach(upload("cover2.txt", "Winter sale in December."))
    assert_equal ["cover2.txt"], file_chunks(manual, "cover").pluck(:filename)
    manual.cover.purge
    assert_empty file_chunks(manual, "cover")

    manual.files.attach(upload("c.txt", "Passwords reset by email."))
    manual.files.find { |file| file.filename.to_s == "c.txt" }.purge_later
    assert_equal ["b.txt"], file_chunks(manual).pluck(:filename)
    manual.files.detach
    assert_empty file_chunks(manual)
  end

  def test_unchanged_files_are_not_read_again
    manual = Manual.create!(name: "Guide", files: [upload("a.txt", "Refunds take 30 days.")])
    SERVER.reset
    manual.update!(views: 3)
    assert_equal 0, manual.index_askable!
    assert_empty embedded

    manual.update!(name: "Handbook") # the context is part of every file passage
    assert_equal "Handbook - a.txt", file_chunks(manual).sole.context
    assert_equal 1, manual.index_askable!(force: true) - 1 # notes is blank, so only the file
  end

  def test_destroying_the_record_removes_file_passages
    manual = Manual.create!(name: "Guide", files: [upload("a.txt", "Refunds take 30 days.")], cover: upload("c.txt", "Summer sale."))
    assert_equal 2, Chunk.where(record_id: manual.id.to_s).count
    manual.destroy!
    assert_equal 0, Chunk.count
  end

  def test_background_jobs
    use_config(indexing: { async: true })
    manual = Manual.create!(name: "Guide")
    perform_enqueued_jobs(only: RagOnRails::IndexJob)

    assert_enqueued_with(job: RagOnRails::IndexJob, args: ["Manual", manual.id]) { manual.files.attach(upload("a.txt", "Refunds take 30 days.")) }
    assert_empty file_chunks(manual)
    perform_enqueued_jobs(only: RagOnRails::IndexJob)
    assert_equal ["a.txt"], file_chunks(manual).pluck(:filename)

    # A file that is not uploaded yet makes the job retry instead of skipping it.
    attachment = manual.files.first
    attachment.blob.service.delete(attachment.blob.key)
    attachment.blob.update!(checksum: "changed")
    assert_raises(RagOnRails::FileMissingError) { RagOnRails::IndexJob.new.perform("Manual", manual.id) }
  end

  def test_one_bad_file_does_not_stop_the_others
    log = StringIO.new
    RagOnRails.stub(:logger, Logger.new(log)) do
      manual = Manual.create!(name: "Guide", files: [upload("old.doc", "\xD0\xCF\x11\xE0 binary".b), upload("a.txt", "Refunds take 30 days.")])
      assert_equal ["a.txt"], file_chunks(manual).pluck(:filename)
      assert_match(/Manual##{manual.id} `files` old\.doc was not indexed\. \.doc files are not supported\. Save it as \.docx/, log.string)

      use_config(indexing: { async: false, max_file_mb: 0.00001 })
      manual.files.attach(upload("big.txt", "Shipping " * 10))
      assert_match "big.txt was not indexed. It is 0.0 MB, above `indexing.max_file_mb`", log.string
    end
  end

  def test_setup_mistakes
    bad = Class.new(ActiveRecord::Base) do
      self.table_name = "manuals"
      def self.name = "BadManual"
      askable :notes, files: :attachments
    end
    RagOnRails.model_names.delete("BadManual")
    error = assert_raises(RagOnRails::ConfigurationError) { bad.ask("refunds") }
    assert_match "names `attachments`, but BadManual has no such attachment. Add `has_many_attached :attachments`", error.message

    assert_match "at least one column or `files:`", assert_raises(RagOnRails::ConfigurationError) { Class.new(ActiveRecord::Base) { askable } }.message
    assert_match "as both a column and a file", assert_raises(RagOnRails::ConfigurationError) { Class.new(ActiveRecord::Base) { askable :notes, files: :notes } }.message
  end

  # Tables created by 0.1.0 have no file columns. Models without files keep
  # working; models with files say what to add.
  def test_tables_from_0_1_0
    connection = ActiveRecord::Base.connection
    connection.remove_index :rag_chunks, name: "index_rag_chunks_on_file_and_position"
    RagOnRails::Chunk::FILE_COLUMNS.each { |column| connection.remove_column :rag_chunks, column }
    RagOnRails::Chunk.reset_column_information

    Policy.create!(title: "Refunds", body: "Refunds take 30 days.")
    assert_equal 1, Policy.ask("refunds").citations.size
    assert_nil Policy.ask("refunds").citations.first.filename

    error = assert_raises(RagOnRails::SetupError) { Manual.ask("refunds") }
    assert_match "needs the columns attachment_id, filename, location", error.message
    assert_match "\"Attached files\" in the README", error.message
  ensure
    RagOnRails::Chunk::FILE_COLUMNS.each { |column| connection.add_column :rag_chunks, column, :string unless connection.column_exists?(:rag_chunks, column) }
    unless connection.index_name_exists?(:rag_chunks, "index_rag_chunks_on_file_and_position")
      connection.add_index :rag_chunks, %i[record_type record_id column_name attachment_id position], unique: true,
                                                                                                    where: "attachment_id IS NOT NULL", name: "index_rag_chunks_on_file_and_position"
    end
    RagOnRails::Chunk.reset_column_information
  end

  def test_health_check_reports_readers_and_files
    Manual.create!(name: "Guide", files: [upload("a.txt", "Refunds take 30 days.")])
    checks = RagOnRails::HealthCheck.new.call.index_by(&:name)
    assert checks["files"].ok
    assert_equal "txt, md, csv, json, html: ok; pdf: ok; docx, pptx, xlsx: ok", checks["files"].message
    assert_equal "1 of 1 records indexed, 1 of 1 attached files; index: inline; every upload waits for its file to be read, consider index: :async", checks["Manual"].message

    RagOnRails::Extractors.stub(:gem_available?, ->(feature) { feature != "pdf/reader" }) do
      failed = RagOnRails::HealthCheck.new.call.find { |check| check.name == "files" }
      refute failed.ok
      assert_match 'pdf: needs gem "pdf-reader"', failed.message
    end
  end
end
