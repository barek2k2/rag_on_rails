# frozen_string_literal: true

module RagOnRails
  module Extractors
    # Picks a reader by file extension, then by content type. Everything runs in
    # Ruby inside the app; no extraction server is needed. Old binary Office
    # formats (.doc, .ppt, .xls), RTF, OpenDocument and scanned PDFs are not
    # supported: those files are skipped and logged.
    #
    # Replace it with RagOnRails.extractor = MyExtractor.new, which needs
    # #call(path, filename:, content_type:) -> [Section] and #signature.
    class Default
      TEXT = %w[txt text md markdown csv tsv log json yml yaml xml].freeze
      HTML = %w[html htm xhtml].freeze
      OFFICE = { "docx" => :Docx, "pptx" => :Pptx, "xlsx" => :Xlsx }.freeze
      # The old format and the one to save it as instead.
      LEGACY = { "doc" => "docx", "dot" => "docx", "rtf" => "docx", "odt" => "docx", "pages" => "docx",
                 "ppt" => "pptx", "pps" => "pptx", "odp" => "pptx", "key" => "pptx",
                 "xls" => "xlsx", "ods" => "xlsx", "numbers" => "xlsx" }.freeze
      SUPPORTED = "pdf, docx, pptx, xlsx, txt, md, csv, json and html"

      # Changing it re-indexes every file, so bump the number when readers change their output.
      def signature = ["default", 1]

      def call(path, filename:, content_type: nil)
        extension = File.extname(filename.to_s).delete_prefix(".").downcase
        type = content_type.to_s

        sections =
          if TEXT.include?(extension) || (extension.empty? && type.start_with?("text/") && type != "text/html")
            Text.call(path)
          elsif HTML.include?(extension) || type == "text/html"
            Html.call(path)
          elsif extension == "pdf" || type == "application/pdf"
            pdf(path, filename)
          elsif OFFICE.key?(extension)
            Extractors.const_get(OFFICE[extension]).call(path)
          else
            unsupported!(extension)
          end

        sections.map { |section| Section.new(clean(section.text), section.location) }.reject { |section| section.text.empty? }
      end

      # For rails rag:check: which formats can be read in this app right now.
      def formats
        office = Extractors.gem_available?("zip") && Extractors.gem_available?("nokogiri")
        [
          ["txt, md, csv, json, html", true, "built in"],
          ["pdf", Extractors.gem_available?("pdf/reader"), "needs gem \"pdf-reader\""],
          ["docx, pptx, xlsx", office, "needs gems \"rubyzip\" and \"nokogiri\""]
        ]
      end

      private

      def pdf(path, filename)
        sections = Pdf.call(path)
        return sections if sections.any? { |section| section.text.strip.present? }

        raise ExtractionError, "#{filename} has no text layer, so it is probably a scanned image. " \
                               "Scanned PDFs are not supported; use a PDF with selectable text."
      end

      def unsupported!(extension)
        if (modern = LEGACY[extension])
          raise ExtractionError, ".#{extension} files are not supported. Save it as .#{modern} and attach that instead."
        end

        kind = extension.empty? ? "This file type" : ".#{extension} files"
        raise ExtractionError, "#{kind} cannot be read. Supported: #{SUPPORTED}."
      end

      def clean(text)
        text.to_s.gsub(/\r\n?/, "\n").gsub(/[ \t ]+\n/, "\n").gsub(/\n{3,}/, "\n\n").strip
      end
    end
  end
end
