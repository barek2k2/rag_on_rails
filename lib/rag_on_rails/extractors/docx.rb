# frozen_string_literal: true

module RagOnRails
  module Extractors
    # Word .docx: paragraphs in order, table rows as "cell | cell".
    module Docx
      module_function

      def call(path)
        Zipped.open(path, "Word .docx") do |zip|
          document = zip.xml("word/document.xml")
          raise ExtractionError, "The file is not a Word .docx document." unless document

          blocks = []
          walk(document.at_xpath("//body"), blocks)
          [Section.new(blocks.reject(&:blank?).join("\n\n"), nil)]
        end
      end

      def walk(node, blocks)
        return unless node

        node.element_children.each do |child|
          case child.name
          when "p" then blocks << paragraph(child)
          when "tbl" then child.xpath("./tr").each { |row| blocks << row(row) }
          else walk(child, blocks) # content controls (sdt), custom XML and similar wrappers
          end
        end
      end

      def row(row)
        row.xpath("./tc").map { |cell| cell.xpath(".//p").map { |p| paragraph(p) }.join(" ").squish }.reject(&:empty?).join(" | ")
      end

      def paragraph(node)
        node.xpath(".//t | .//tab | .//br | .//cr").map do |part|
          case part.name
          when "t" then part.text
          when "tab" then "\t"
          else "\n"
          end
        end.join
      end
    end
  end
end
