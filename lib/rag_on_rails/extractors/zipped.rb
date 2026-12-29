# frozen_string_literal: true

module RagOnRails
  module Extractors
    # .docx, .pptx and .xlsx are zip files of XML. Opens one and reads its parts.
    class Zipped
      # A small upload can unpack into a huge part (a "zip bomb"): a 145 KB file
      # can hold 50 MB of XML, which takes close to 1 GB of memory to parse.
      # Real Office files stay far below these limits.
      MAX_PART_BYTES = 20 * 1024 * 1024
      MAX_TOTAL_BYTES = 100 * 1024 * 1024

      def self.open(path, kind)
        Extractors.require_gem!("zip", "rubyzip", kind)
        Extractors.require_gem!("nokogiri", "nokogiri", kind)
        read(path, kind) { |zip| yield new(zip) }
      end

      def self.read(path, kind, &block)
        Zip::File.open(path, &block)
      rescue Zip::Error
        raise ExtractionError, "The file is not a valid #{kind} file (it could not be unzipped)."
      end

      def initialize(zip)
        @zip = zip
        @unpacked = 0
      end

      def names = @zip.entries.map(&:name)

      # Parsed XML of one part, or nil when the file does not have it. With
      # `plain`, namespaces are removed so XPath can use bare names like //p.
      def xml(name, plain: true)
        entry = @zip.find_entry(name)
        return nil unless entry

        document = Nokogiri::XML(unpack(entry), nil, nil, Nokogiri::XML::ParseOptions::DEFAULT_XML | Nokogiri::XML::ParseOptions::NONET)
        plain ? document.remove_namespaces! : document
      end

      # Maps relationship ids (rId1...) to part paths, for a part such as xl/workbook.xml.
      def relationships(part)
        folder = File.dirname(part)
        rels = xml("#{folder}/_rels/#{File.basename(part)}.rels")
        return {} unless rels

        rels.xpath("//Relationship").to_h do |relationship|
          target = relationship["Target"].to_s
          [relationship["Id"], target.start_with?("/") ? target.delete_prefix("/") : File.join(folder, target)]
        end
      end

      # The value of a namespaced attribute such as r:id, whatever its prefix.
      def self.relationship_id(node)
        node.attribute_nodes.find { |attribute| attribute.name == "id" && attribute.namespace }&.value
      end

      private

      # Reads at most the limit, whatever size the zip claims: that size is
      # written by whoever made the file.
      def unpack(entry)
        limit = [MAX_PART_BYTES, MAX_TOTAL_BYTES - @unpacked].min
        data = entry.get_input_stream { |stream| stream.read(limit + 1) }.to_s
        if data.bytesize > limit
          raise ExtractionError, "#{entry.name} inside the file unpacks to more than #{limit / 1024 / 1024} MB, so the file was not read."
        end

        @unpacked += data.bytesize
        # Office files never declare a DTD. Refusing one rules out entity tricks
        # (external entities, "billion laughs") whatever libxml2 version is installed.
        if data.match?(/<!DOCTYPE/i)
          raise ExtractionError, "#{entry.name} inside the file declares a DTD, which Office files never do, so the file was not read."
        end

        data
      rescue Zip::Error
        raise ExtractionError, "#{entry.name} inside the file could not be unpacked."
      end
    end
  end
end
