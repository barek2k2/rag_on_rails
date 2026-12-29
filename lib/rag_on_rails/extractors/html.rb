# frozen_string_literal: true

module RagOnRails
  module Extractors
    # The visible text of an HTML page, one paragraph per block element and
    # table rows as "cell | cell".
    module Html
      BLOCKS = %w[p div section article header footer li h1 h2 h3 h4 h5 h6 blockquote pre br table ul ol].freeze

      module_function

      def call(path)
        Extractors.require_gem!("nokogiri", "nokogiri", "HTML")
        document = Nokogiri::HTML(Text.decode(File.binread(path)))
        document.css("script, style, noscript, template").remove
        document.css("tr").reverse_each do |row| # innermost first, for nested tables
          cells = row.xpath("./th | ./td").map { |cell| cell.text.squish }.reject(&:empty?)
          row.replace(Nokogiri::XML::Text.new("\n\n#{cells.join(' | ')}\n\n", document))
        end
        document.css(BLOCKS.join(", ")).each { |node| node.add_next_sibling(Nokogiri::XML::Text.new("\n\n", document)) }
        root = document.at("body") || document.root
        [Section.new(root ? root.text.gsub(/[ \t]+/, " ") : "", nil)]
      end
    end
  end
end
