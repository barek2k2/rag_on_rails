# frozen_string_literal: true

module RagOnRails
  module Extractors
    # Excel .xlsx: one section per sheet, one paragraph per row. When the first
    # row looks like headers, each row reads "Header: value | Header: value", so
    # a passage still makes sense without the rest of the sheet.
    module Xlsx
      module_function

      def call(path)
        Zipped.open(path, "Excel .xlsx") do |zip|
          workbook = zip.xml("xl/workbook.xml", plain: false)
          raise ExtractionError, "The file is not an Excel .xlsx workbook." unless workbook

          shared = shared_strings(zip)
          relationships = zip.relationships("xl/workbook.xml")
          workbook.xpath("//*[local-name()='sheet']").filter_map do |sheet|
            document = zip.xml(relationships[Zipped.relationship_id(sheet)].to_s)
            next unless document

            Section.new(lines(rows(document, shared)).join("\n\n"), "sheet #{sheet['name']}")
          end
        end
      end

      def shared_strings(zip)
        zip.xml("xl/sharedStrings.xml")&.xpath("//si")&.map { |item| item.xpath(".//t[not(ancestor::rPh)]").map(&:text).join } || []
      end

      def rows(document, shared)
        document.xpath("//sheetData/row").filter_map do |row|
          values = []
          row.xpath("./c").each_with_index do |cell, index|
            position = column_index(cell["r"]) || index
            values[position] = value(cell, shared).to_s.strip
          end
          values.map(&:to_s) if values.any?(&:present?)
        end
      end

      def value(cell, shared)
        raw = cell.at_xpath("./v")&.text
        case cell["t"]
        when "s" then shared[raw.to_i]
        when "inlineStr" then cell.xpath(".//t").map(&:text).join
        when "b" then raw == "1" ? "TRUE" : "FALSE"
        else raw
        end
      end

      # "C7" -> 2
      def column_index(reference)
        letters = reference.to_s[/\A[A-Z]+/]
        letters&.each_char&.reduce(0) { |sum, char| (sum * 26) + (char.ord - 64) }&.-(1)
      end

      def lines(rows)
        header = rows.first
        return rows.map { |row| row.reject(&:empty?).join(" | ") } unless rows.size > 1 && header?(header)

        rows.drop(1).map do |row|
          row.each_with_index.filter_map do |value, index|
            next if value.empty?

            name = header[index].to_s
            name.empty? ? value : "#{name}: #{value}"
          end.join(" | ")
        end
      end

      def header?(row)
        cells = row.reject(&:empty?)
        cells.any? && cells.none? { |cell| cell.match?(/\A-?\d+([.,]\d+)?\z/) }
      end
    end
  end
end
