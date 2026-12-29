# frozen_string_literal: true

require "test_helper"
require "tempfile"

# Uploaded files, questions and config come from people; these are the limits that keep them safe.
class SecurityTest < TestCase
  include TestFiles
  Chunk = RagOnRails::Chunk

  def upload(filename, bytes) = { io: StringIO.new(bytes), filename: filename }
  def file_chunks(record) = Chunk.where(record_id: record.id.to_s, column_name: "files")

  def read(filename, bytes)
    Tempfile.create(["upload", File.extname(filename)]) do |file|
      file.binmode
      file.write(bytes)
      file.flush
      RagOnRails.extractor.call(file.path, filename: filename, content_type: nil)
    end
  end

  def word_xml(body) = %(<?xml version="1.0"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>#{body}</w:body></w:document>)

  def test_zip_bombs_are_refused
    # 21 MB of XML that zips to a few KB.
    bomb = zip("word/document.xml" => word_xml("<w:p><w:r><w:t>#{'a' * (21 * 1024 * 1024)}</w:t></w:r></w:p>"))
    assert_operator bomb.bytesize, :<, 100_000
    error = assert_raises(RagOnRails::ExtractionError) { read("bomb.docx", bomb) }
    assert_match "word/document.xml inside the file unpacks to more than 20 MB", error.message
  end

  def test_all_parts_together_are_limited_too
    parts = (1..6).to_h { |i| ["ppt/slides/slide#{i}.xml", "<p:sld><a:t>#{'b' * (18 * 1024 * 1024)}</a:t></p:sld>"] }
    zip = RagOnRails::Extractors::Zipped
    Tempfile.create(["deck", ".pptx"]) do |file|
      file.binmode
      file.write(zip(parts))
      file.flush
      error = assert_raises(RagOnRails::ExtractionError) do
        zip.open(file.path, "PowerPoint .pptx") { |deck| (1..6).each { |i| deck.xml("ppt/slides/slide#{i}.xml") } }
      end
      # Slide 6 gets what is left of the 100 MB after 5 x 18 MB.
      assert_match "slide6.xml inside the file unpacks to more than 9 MB", error.message
    end
  end

  def test_xml_with_a_dtd_is_refused
    secret = Tempfile.create("secret").tap { |file| file.write("TOP-SECRET") && file.flush }
    xxe = %(<?xml version="1.0"?><!DOCTYPE d [<!ENTITY x SYSTEM "file://#{secret.path}">]>) +
          word_xml("<w:p><w:r><w:t>&x;</w:t></w:r></w:p>").delete_prefix(%(<?xml version="1.0"?>))
    error = assert_raises(RagOnRails::ExtractionError) { read("xxe.docx", zip("word/document.xml" => xxe)) }
    assert_match "declares a DTD", error.message
  ensure
    secret&.close
  end

  def test_a_reader_crash_skips_only_that_file
    log = StringIO.new
    crashing = Object.new
    def crashing.signature = ["crashing", 1]
    def crashing.call(path, filename:, content_type:)
      raise NoMethodError, "undefined method for a broken PDF" if filename == "broken.pdf"

      [RagOnRails::Extractors::Section.new(File.read(path), nil)]
    end

    RagOnRails.stub(:extractor, -> { crashing }) do # stub calls anything callable, so wrap it
      RagOnRails.stub(:logger, Logger.new(log)) do
        manual = Manual.create!(name: "Guide", notes: "Open daily.", files: [upload("broken.pdf", "%PDF"), upload("a.txt", "Refunds take 30 days.")])
        assert_equal ["a.txt"], file_chunks(manual).pluck(:filename)
        assert Chunk.exists?(record_id: manual.id.to_s, column_name: "notes")
      end
    end
    assert_match "broken.pdf was not indexed. It could not be read (NoMethodError: undefined method for a broken PDF)", log.string
  end

  def test_only_the_first_max_file_chars_are_indexed
    use_config(indexing: { async: false, max_file_chars: 100 })
    log = StringIO.new
    RagOnRails.stub(:logger, Logger.new(log)) do
      manual = Manual.create!(name: "Guide", files: [upload("long.txt", "Refunds take thirty days. " * 40)])
      assert_operator file_chunks(manual).sum("length(content)"), :<=, 100
    end
    assert_match "long.txt has 1039 characters of text; only the first 100 (`indexing.max_file_chars`) were indexed", log.string
  end

  def test_questions_have_a_length_limit
    use_config(retrieval: { max_question_chars: 20 })
    error = assert_raises(ArgumentError) { Policy.ask("a" * 21) }
    assert_equal "The question is 21 characters, above `retrieval.max_question_chars` (20).", error.message
  end

  def test_numeric_host_names_are_not_local
    # Resolvers read these as 8.8.8.8, so they would send text out of the network.
    %w[http://134744072/v1 http://0x08080808/v1].each do |url|
      refute RagOnRails::Configuration.local_url?(url), url
      assert_raises(RagOnRails::ConfigurationError) { use_config(embedding: { base_url: url }) }
    end
    assert RagOnRails::Configuration.local_url?("http://ollama:11434/v1")
  end

  def test_error_messages_leave_out_passwords_in_urls
    use_config(embedding: { base_url: "http://user:s3cret@127.0.0.1:1/v1" })
    error = assert_raises(RagOnRails::ConnectionError) { RagOnRails.embedder.embed_query("x") }
    refute_includes error.message, "s3cret"
    assert_includes error.message, "http://127.0.0.1:1/v1/embeddings"
  end

  def test_question_text_cannot_inject_sql
    Policy.create!(title: "Returns", body: "Refunds are paid within 30 days.")
    ["refund'); DROP TABLE policies; --", "a & b | !c", "x' OR 1=1 --", "\\'; SELECT pg_sleep(5); --", "$1 :* <-> ()"].each do |question|
      assert_kind_of RagOnRails::Result, Policy.ask(question)
    end
    assert_equal 1, Policy.count

    # Every word may match: the & operators become |, and nothing else changes.
    keyword = RagOnRails::Searchers::Keyword.new(Chunk.all, "refund shipping", language: "english")
    assert_equal "'refund' | 'ship'", Chunk.connection.select_value("SELECT #{keyword.send(:tsquery)}::text")
  end
end
