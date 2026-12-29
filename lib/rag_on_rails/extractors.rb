# frozen_string_literal: true

module RagOnRails
  # Turns an attached file into text. Each reader returns sections: a PDF has one
  # per page, a deck one per slide, a spreadsheet one per sheet, so citations can
  # say where a passage came from.
  module Extractors
    Section = Struct.new(:text, :location)

    autoload :Default, "rag_on_rails/extractors/default"
    autoload :Text, "rag_on_rails/extractors/text"
    autoload :Html, "rag_on_rails/extractors/html"
    autoload :Pdf, "rag_on_rails/extractors/pdf"
    autoload :Zipped, "rag_on_rails/extractors/zipped"
    autoload :Docx, "rag_on_rails/extractors/docx"
    autoload :Pptx, "rag_on_rails/extractors/pptx"
    autoload :Xlsx, "rag_on_rails/extractors/xlsx"

    module_function

    # The readers for PDF and Office files use gems that rag_on_rails does not
    # force on every app. Apps that attach those files add them to their Gemfile.
    def require_gem!(feature, gem_name, purpose)
      require feature
    rescue LoadError
      raise ExtractionError, "Reading #{purpose} files needs the #{gem_name} gem. " \
                             "Add `gem \"#{gem_name}\"` to your Gemfile and run bundle install."
    end

    def gem_available?(feature)
      require feature
      true
    rescue LoadError
      false
    end
  end
end
