# frozen_string_literal: true

module RagOnRails
  # A chunk on its way through the pipeline, with everything known about it.
  Candidate = Struct.new(:chunk, :vector_rank, :similarity, :keyword_rank, :keyword_score,
                         :fused_score, :rerank_score, :kept, :reason, keyword_init: true) do
    # Reciprocal Rank Fusion: uses positions only, because vector and keyword
    # scores are on different scales.
    def fuse!(constant = 60)
      self.fused_score = [vector_rank, keyword_rank].compact.sum { |rank| 1.0 / (constant + rank) }
    end

    def text = chunk.text
    def record_id = chunk.record_id
    def column = chunk.column_name.to_sym
    def attachment_id = file_attribute(:attachment_id)
    def filename = file_attribute(:filename)
    def location = file_attribute(:location)
    def file_attribute(name) = chunk.has_attribute?(name) ? chunk[name] : nil
    def order_score = rerank_score || fused_score
  end
end
