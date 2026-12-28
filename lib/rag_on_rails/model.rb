# frozen_string_literal: true

module RagOnRails
  # Adds the `askable` macro to every Active Record class.
  module Model
    # askable :body
    # askable :body, :summary, context: :title
    # askable :body, context: ->(policy) { "#{policy.country} #{policy.title}" }
    #
    # `context` is added to every chunk before embedding, so a passage like
    # "It expires after 30 days" can still be found.
    def askable(*columns, context: nil)
      raise ConfigurationError, "askable needs at least one column" if columns.empty?

      class_attribute :askable_columns, instance_writer: false, default: columns.map(&:to_sym).freeze
      class_attribute :askable_context_source, instance_writer: false, default: context
      extend ClassMethods
      include InstanceMethods

      after_save { @askable_dirty ||= askable_text_changed? }
      after_rollback { @askable_dirty = false }
      after_commit :enqueue_askable_index, on: %i[create update]
      after_destroy :remove_askable_chunks

      RagOnRails.model_names << name if name
    end

    module ClassMethods
      # Works on the model and on any relation: Policy.where(country: "US").ask("...")
      def ask(question, columns: nil)
        ActiveSupport::Notifications.instrument("ask.rag_on_rails", model: name, question: question) do |payload|
          retriever = askable_search(question, columns: columns)
          text = retriever.kept.any? ? RagOnRails.reasoner.answer(retriever.question, retriever.kept) : nil
          payload[:result] = Result.new(retriever: retriever, text: text, no_answer_text: RagOnRails.config[:reasoning][:no_answer_text])
        end
      end

      # Retrieval only, without calling the reasoning model.
      def askable_search(question, columns: nil)
        Retriever.new(model: self, scope: all, question: question, columns: columns).call
      end

      # Indexes every record in the current scope. Unchanged records are skipped.
      def index_askable!(force: false)
        count = 0
        find_each do |record|
          count += 1 if record.index_askable!(force: force).positive?
        end
        count
      end

      # Removes chunks left behind by delete_all and similar, which skip callbacks.
      def prune_askable!
        key = "#{quoted_table_name}.#{connection.quote_column_name(primary_key)}"
        Chunk.where(record_type: base_class.name).where.not(record_id: base_class.unscoped.select(Arel.sql("CAST(#{key} AS varchar)"))).delete_all
      end
    end

    module InstanceMethods
      def index_askable!(force: false) = Indexer.new(self).call(force: force)

      def askable_context
        case (source = askable_context_source)
        when nil then nil
        when Proc then source.call(self)
        else Array(source).filter_map { |name| public_send(name).presence }.join(" - ")
        end
      end

      private

      def askable_text_changed?
        watched = askable_columns.map(&:to_s)
        watched += Array(askable_context_source).map(&:to_s) unless askable_context_source.is_a?(Proc)
        # A proc or a plain method can depend on anything, so let the indexer decide.
        return true if askable_context_source.is_a?(Proc) || watched.any? { |name| !self.class.column_names.include?(name) }

        watched.any? { |name| saved_change_to_attribute?(name) }
      end

      def enqueue_askable_index
        return unless @askable_dirty

        @askable_dirty = false
        RagOnRails.config[:indexing][:async] ? IndexJob.perform_later(self.class.base_class.name, id) : self.class.unscoped.find(id).index_askable!
      rescue RagOnRails::Error => e
        # The record is already saved, so an indexing problem must not look like a failed save.
        RagOnRails.logger.error("[rag_on_rails] #{self.class.name}##{id} was saved but not indexed. #{e.message} " \
                                "Afterwards run: rails \"rag:index[#{self.class.name}]\"")
      end

      def remove_askable_chunks
        return unless RagOnRails.setup_verified || Chunk.connection.table_exists?(Setup::TABLE)

        Indexer.chunks_for(self.class, id).delete_all
      end
    end
  end
end
