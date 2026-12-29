# frozen_string_literal: true

require "erb"
require "stringio"
require "zip"

# Builds small but real PDF and Office files in memory, so the readers are
# tested against the same structure that Word, PowerPoint and Excel write.
module TestFiles
  W = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"'
  P = 'xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"'
  A = 'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"'
  S = 'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"'
  R = 'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"'
  RELS = 'xmlns="http://schemas.openxmlformats.org/package/2006/relationships"'

  module_function

  def x(text) = ERB::Util.html_escape(text.to_s)

  # One page per string; an empty string makes a page without text, like a scan.
  def pdf(*pages)
    objects = ["<< /Type /Catalog /Pages 2 0 R >>",
               "<< /Type /Pages /Kids [#{pages.each_index.map { |i| "#{4 + (i * 2)} 0 R" }.join(' ')}] /Count #{pages.size} >>",
               "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
    pages.each_with_index do |text, i|
      stream = text.empty? ? "" : "BT /F1 12 Tf 72 720 Td (#{text.gsub(/([()\\])/, '\\\\\1')}) Tj ET"
      objects << "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R >> >> /Contents #{5 + (i * 2)} 0 R >>"
      objects << "<< /Length #{stream.bytesize} >>\nstream\n#{stream}\nendstream"
    end

    out = +"%PDF-1.4\n"
    offsets = objects.each_with_index.map do |object, i|
      offset = out.bytesize
      out << "#{i + 1} 0 obj\n#{object}\nendobj\n"
      offset
    end
    xref = out.bytesize
    out << "xref\n0 #{objects.size + 1}\n0000000000 65535 f \n" << offsets.map { |offset| format("%010d 00000 n \n", offset) }.join
    out << "trailer\n<< /Size #{objects.size + 1} /Root 1 0 R >>\nstartxref\n#{xref}\n%%EOF\n"
  end

  def docx(paragraphs, table: [])
    body = paragraphs.map { |text| "<w:p><w:r><w:t>#{x(text)}</w:t></w:r></w:p>" }.join
    rows = table.map { |row| "<w:tr>#{row.map { |cell| "<w:tc><w:p><w:r><w:t>#{x(cell)}</w:t></w:r></w:p></w:tc>" }.join}</w:tr>" }
    body += "<w:tbl>#{rows.join}</w:tbl>" if table.any?
    zip("word/document.xml" => %(<?xml version="1.0"?><w:document #{W}><w:body>#{body}<w:sectPr/></w:body></w:document>))
  end

  # slides: texts by file number; order: file numbers in presentation order.
  def pptx(slides, order: (1..slides.size).to_a)
    files = {
      "ppt/presentation.xml" => %(<p:presentation #{P} #{R}><p:sldIdLst>#{order.map { |n| %(<p:sldId id="#{255 + n}" r:id="rId#{n}"/>) }.join}</p:sldIdLst></p:presentation>),
      "ppt/_rels/presentation.xml.rels" => %(<Relationships #{RELS}>#{slides.each_index.map { |i| %(<Relationship Id="rId#{i + 1}" Target="slides/slide#{i + 1}.xml"/>) }.join}</Relationships>)
    }
    slides.each_with_index do |lines, i|
      paragraphs = Array(lines).map { |line| "<a:p><a:r><a:t>#{x(line)}</a:t></a:r></a:p>" }.join
      files["ppt/slides/slide#{i + 1}.xml"] = %(<p:sld #{P} #{A}><p:cSld><p:spTree><p:sp><p:txBody>#{paragraphs}</p:txBody></p:sp></p:spTree></p:cSld></p:sld>)
    end
    zip(files)
  end

  # sheets: { "Name" => [[cell, ...], ...] }. Strings go to the shared table, numbers inline.
  def xlsx(sheets)
    shared = []
    files = {
      "xl/workbook.xml" => %(<workbook #{S} #{R}><sheets>#{sheets.keys.each_with_index.map { |name, i| %(<sheet name="#{x(name)}" sheetId="#{i + 1}" r:id="rId#{i + 1}"/>) }.join}</sheets></workbook>),
      "xl/_rels/workbook.xml.rels" => %(<Relationships #{RELS}>#{sheets.each_key.with_index.map { |_, i| %(<Relationship Id="rId#{i + 1}" Target="worksheets/sheet#{i + 1}.xml"/>) }.join}</Relationships>)
    }
    sheets.values.each_with_index do |rows, i|
      xml = rows.each_with_index.map do |row, r|
        cells = row.each_with_index.filter_map do |value, c|
          ref = "#{('A'.ord + c).chr}#{r + 1}"
          next if value.nil?

          if value.is_a?(Numeric)
            %(<c r="#{ref}"><v>#{value}</v></c>)
          else
            shared << value.to_s
            %(<c r="#{ref}" t="s"><v>#{shared.size - 1}</v></c>)
          end
        end
        %(<row r="#{r + 1}">#{cells.join}</row>)
      end
      files["xl/worksheets/sheet#{i + 1}.xml"] = %(<worksheet #{S}><sheetData>#{xml.join}</sheetData></worksheet>)
    end
    files["xl/sharedStrings.xml"] = %(<sst #{S}>#{shared.map { |text| "<si><t>#{x(text)}</t></si>" }.join}</sst>)
    zip(files)
  end

  def zip(files)
    Zip::OutputStream.write_buffer(StringIO.new) do |out|
      files.each do |name, content|
        out.put_next_entry(name)
        out.write(content)
      end
    end.string
  end
end
