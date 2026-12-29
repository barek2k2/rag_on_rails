# frozen_string_literal: true

module RagOnRails
  module Extractors
    # PowerPoint .pptx: one section per slide, in presentation order.
    module Pptx
      module_function

      def call(path)
        Zipped.open(path, "PowerPoint .pptx") do |zip|
          slides = slide_parts(zip)
          raise ExtractionError, "The file is not a PowerPoint .pptx presentation." if slides.empty?

          slides.each_with_index.map do |part, index|
            document = zip.xml(part)
            lines = document ? document.xpath("//p").map { |p| p.xpath(".//t").map(&:text).join } : []
            Section.new(lines.reject(&:blank?).join("\n"), "slide #{index + 1}")
          end
        end
      end

      # The slide list in ppt/presentation.xml gives the order people see. Files
      # are named slide1.xml, slide2.xml... but that is not always the same order.
      def slide_parts(zip)
        presentation = zip.xml("ppt/presentation.xml", plain: false)
        relationships = zip.relationships("ppt/presentation.xml")
        ordered = presentation&.xpath("//*[local-name()='sldId']")&.filter_map { |node| relationships[Zipped.relationship_id(node)] }
        return ordered if ordered.present?

        zip.names.grep(%r{\Appt/slides/slide\d+\.xml\z}).sort_by { |name| name[/(\d+)\.xml\z/, 1].to_i }
      end
    end
  end
end
