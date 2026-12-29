# frozen_string_literal: true

module RagOnRails
  module Extractors
    # Plain text, Markdown, CSV and similar files.
    module Text
      module_function

      def call(path) = [Section.new(decode(File.binread(path)), nil)]

      # Files come from users, so the encoding is a guess: a byte order mark if
      # there is one, then UTF-8, then Windows-1252, which every byte is valid in.
      def decode(bytes)
        bytes = bytes.b
        if bytes.start_with?("\xEF\xBB\xBF".b)
          bytes = bytes.byteslice(3..)
        elsif bytes.start_with?("\xFF\xFE".b)
          return bytes.byteslice(2..).force_encoding(Encoding::UTF_16LE).encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
        elsif bytes.start_with?("\xFE\xFF".b)
          return bytes.byteslice(2..).force_encoding(Encoding::UTF_16BE).encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
        end

        utf8 = bytes.dup.force_encoding(Encoding::UTF_8)
        return utf8 if utf8.valid_encoding?

        bytes.force_encoding(Encoding::Windows_1252).encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
      end
    end
  end
end
