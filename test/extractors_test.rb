# frozen_string_literal: true

require "test_helper"
require "tempfile"

class ExtractorsTest < TestCase
  include TestFiles

  def read(filename, bytes, content_type: nil, extractor: RagOnRails.extractor)
    Tempfile.create(["upload", File.extname(filename)]) do |file|
      file.binmode
      file.write(bytes)
      file.flush
      extractor.call(file.path, filename: filename, content_type: content_type).map { |section| [section.location, section.text] }
    end
  end

  def test_text_files_and_their_encodings
    assert_equal [[nil, "Refunds take 30 days."]], read("a.txt", "\xEF\xBB\xBFRefunds take 30 days.\r\n".b)
    assert_equal [[nil, "Café menu"]], read("b.md", "Caf\xE9 menu".b) # Windows-1252
    assert_equal [[nil, "Ünïcode"]], read("c.txt", "\xFF\xFE".b + "Ünïcode".encode("UTF-16LE").b)
    assert_equal [[nil, "item,price\nlaptop,999"]], read("d.csv", "item,price\nlaptop,999\n")
    assert_equal [[nil, "no extension"]], read("README", "no extension", content_type: "text/plain")
    assert_empty read("empty.txt", "  \n ")
  end

  def test_html_keeps_visible_text_in_paragraphs
    html = "<html><head><style>p{}</style><script>alert(1)</script></head><body><h1>Returns</h1><p>Within <b>30</b> days.</p>" \
           "<table><tr><th>Item</th><th>Days</th></tr><tr><td>Laptop</td><td>14</td></tr></table></body></html>"
    assert_equal [[nil, "Returns\n\nWithin 30 days.\n\nItem | Days\n\nLaptop | 14"]], read("page.html", html)
  end

  def test_pdf_one_section_per_page
    assert_equal [["page 1", "Refunds take 30 days."], ["page 2", "Shipping is free (over $50)."]],
                 read("terms.pdf", pdf("Refunds take 30 days.", "Shipping is free (over $50)."))
  end

  def test_docx_paragraphs_and_tables
    bytes = docx(["Return policy", "Items can be returned within 30 days."], table: [["Item", "Days"], ["Laptop", "14"]])
    assert_equal [[nil, "Return policy\n\nItems can be returned within 30 days.\n\nItem | Days\n\nLaptop | 14"]], read("policy.docx", bytes)
  end

  def test_pptx_follows_presentation_order
    bytes = pptx([["Second", "shipping is free"], ["First", "refunds in 30 days"]], order: [2, 1])
    assert_equal [["slide 1", "First\nrefunds in 30 days"], ["slide 2", "Second\nshipping is free"]], read("deck.pptx", bytes)
  end

  def test_xlsx_rows_carry_their_headers
    bytes = xlsx("Prices" => [["Item", "Price", "Note"], ["Laptop", 999, nil], ["Mouse", 25, "wireless"]], "Empty" => [], "Codes" => [[1, 2], [3, 4]])
    assert_equal [["sheet Prices", "Item: Laptop | Price: 999\n\nItem: Mouse | Price: 25 | Note: wireless"], ["sheet Codes", "1 | 2\n\n3 | 4"]],
                 read("book.xlsx", bytes)
  end

  def test_unreadable_files_say_why
    { "old.doc" => "docx", "deck.ppt" => "pptx", "book.xls" => "xlsx", "notes.rtf" => "docx", "sheet.ods" => "xlsx" }.each do |name, modern|
      error = assert_raises(RagOnRails::ExtractionError) { read(name, "\xD0\xCF\x11\xE0 binary".b) }
      assert_equal ".#{File.extname(name).delete('.')} files are not supported. Save it as .#{modern} and attach that instead.", error.message
    end
    assert_equal ".png files cannot be read. Supported: pdf, docx, pptx, xlsx, txt, md, csv, json and html.",
                 assert_raises(RagOnRails::ExtractionError) { read("photo.png", "\x89PNG".b) }.message

    assert_match "Scanned PDFs are not supported", assert_raises(RagOnRails::ExtractionError) { read("scan.pdf", pdf("")) }.message
    assert_match "not a valid Word .docx", assert_raises(RagOnRails::ExtractionError) { read("broken.docx", "not a zip") }.message
    assert_match "could not be read", assert_raises(RagOnRails::ExtractionError) { read("broken.pdf", "%PDF-1.4 nonsense") }.message
  end

  def test_missing_reader_gem_names_the_gem
    error = assert_raises(RagOnRails::ExtractionError) { RagOnRails::Extractors.require_gem!("no/such/library", "pdf-reader", "PDF") }
    assert_equal 'Reading PDF files needs the pdf-reader gem. Add `gem "pdf-reader"` to your Gemfile and run bundle install.', error.message
  end
end
