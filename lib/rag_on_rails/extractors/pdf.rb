# frozen_string_literal: true

module RagOnRails
  module Extractors
    # One section per page, using the pdf-reader gem.
    module Pdf
      module_function

      def call(path)
        Extractors.require_gem!("pdf/reader", "pdf-reader", "PDF")
        read(path)
      end

      def read(path)
        PDF::Reader.new(path).pages.each_with_index.map do |page, index|
          # pdf-reader keeps the page layout with runs of spaces; they only add noise.
          Section.new(page.text.gsub(/[ \t]{2,}/, " "), "page #{index + 1}")
        end
      rescue PDF::Reader::EncryptedPDFError
        raise ExtractionError, "The PDF is password-protected, so its text cannot be read."
      rescue PDF::Reader::MalformedPDFError, PDF::Reader::UnsupportedFeatureError => e
        raise ExtractionError, "The PDF could not be read: #{e.message}"
      end
    end
  end
end
