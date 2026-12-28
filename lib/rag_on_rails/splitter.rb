# frozen_string_literal: true

module RagOnRails
  # Finds paragraph and sentence boundaries as [start, end) offsets, so every
  # chunk is an exact slice of the original text and can be quoted as is.
  # Browsers submit form text with \r\n line endings on every system.
  module Splitter
    module_function

    def paragraphs(text) = spans(text, /\r?\n[ \t]*\r?\n\s*/)
    def sentences(text) = spans(text, /(?<=[.!?])\s+|(?<=[。！？])|[\r\n]+/)

    # Cuts a span that is still too long, at whitespace where possible.
    def hard_split(text, (from, to), max)
      pieces = []
      while to - from > max
        cut = text.rindex(/\s/, from + max)
        cut = from + max if cut.nil? || cut <= from
        pieces << [from, cut]
        from = cut
        from += 1 while from < to && text[from].match?(/\s/)
      end
      pieces << [from, to] if from < to
      pieces
    end

    def spans(text, separator)
      result = []
      position = 0
      while position < text.length && (match = text.match(separator, position))
        result << [position, match.begin(0)]
        position = match.end(0) > position ? match.end(0) : position + 1
      end
      result << [position, text.length]
      result.select { |from, to| to > from && text[from...to].match?(/\S/) }
    end

    # Joins neighbouring spans while they fit in max characters.
    def pack(text, units, max)
      units.each_with_object([]) do |(from, to), packed|
        if packed.any? && to - packed.last[0] <= max
          packed.last[1] = to
        else
          packed << [from, to]
        end
      end.map { |from, to| text[from...to].strip }
    end
  end
end
