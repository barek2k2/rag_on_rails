# frozen_string_literal: true

module RagOnRails
  # Adds the `askable` macro to every Active Record class.
  module Model
    # askable :body
    # askable :body, :summary, context: :title
    # askable :body, context: ->(policy) { "#{policy.country} #{policy.title}" }
    # askable :body, files: [:documents, :cover_letter], context: :title
    #
    # `context` is added to every chunk before embedding, so a passage like
    # "It expires after 30 days" can still be found.
    #
    # `files` names Active Storage attachments (has_one_attached or
    # has_many_attached). Their text is read, split and searched like a column.
    #
    # `index` says when a save or a file change is indexed:
    #   :async   in a background job (on `queue`, or `indexing.queue`)
    #   :inline  inside the save
    #   false    never on its own; run rails rag:index or Model.index_askable!
    # Left out, it follows `indexing.mode` in config/rag_on_rails.yml.
    # RagOnRails.indexing(mode) { ... } overrides both for a block of code.
    def askable(*columns, files: nil, context: nil, index: nil, queue: nil)
      columns = columns.map(&:to_sym)
      files = Array(files).map(&:to_sym)
      raise ConfigurationError, "askable needs at least one column or `files:`" if columns.empty? && files.empty?
      if (both = columns & files).any?
        raise ConfigurationError, "askable lists #{both.map { |name| "`#{name}`" }.join(', ')} as both a column and a file. Name each once."
      end

      Model.check_mode!(index, "askable index:") unless index.nil?
      if queue && !(queue.is_a?(String) || queue.is_a?(Symbol))
        raise ConfigurationError, "askable queue: must be a queue name such as :rag_files, not #{queue.inspect}"
      end
      if queue && !index.nil? && index != :async
        raise ConfigurationError, "askable queue: only applies to index: :async, but index is #{index.inspect}"
      end

      class_attribute :askable_columns, instance_writer: false, default: columns.freeze
      class_attribute :askable_files, instance_writer: false, default: files.freeze
      class_attribute :askable_context_source, instance_writer: false, default: context
      class_attribute :askable_index, instance_writer: false, default: index
      class_attribute :askable_queue, instance_writer: false, default: queue&.to_s
      extend ClassMethods
      include InstanceMethods

      # The mode is taken at save time, so a RagOnRails.indexing block still
      # applies when the transaction commits after the block has ended.
      after_save do
        @askable_dirty ||= askable_text_changed?
        @askable_mode ||= RagOnRails.indexing_override
      end
      after_rollback { @askable_dirty = false; @askable_mode = nil }
      after_commit :enqueue_askable_index, on: %i[create update]
      after_destroy :remove_askable_chunks

      RagOnRails.model_names << name if name
    end

    MODES = [:async, :inline, false].freeze

    def self.check_mode!(mode, where)
      return if MODES.include?(mode)

      raise ConfigurationError, "#{where} must be :async, :inline or false, not #{mode.inspect}"
    end

    # :async, :inline or false for this model right now: a RagOnRails.indexing
    # block, then the model's `index:`, then `indexing.mode`.
    def self.mode_for(model, override = RagOnRails.indexing_override)
      return override.value if override
      return model.askable_index unless model.askable_index.nil?

      RagOnRails.config.index_mode
    end

    def self.queue_for(model) = model.askable_queue || RagOnRails.config[:indexing][:queue].to_s

    # Indexes one record now, in a job, or not at all, depending on its mode.
    # A record that no longer exists has its chunks removed instead.
    def self.index_later(model, id, override = RagOnRails.indexing_override)
      case mode_for(model, override)
      when false then nil
      when :async then enqueue(model, id)
      else
        record = model.unscoped.find_by(model.primary_key => id)
        record ? record.index_askable! : Indexer.chunks_for(model, id).delete_all
      end
    rescue RagOnRails::Error => e
      not_indexed(model, id, e.message)
    end

    # To RagOnRails.enqueue when the app set one, else to Active Job.
    def self.enqueue(model, id)
      name = model.base_class.name
      queue = queue_for(model)
      if (custom = RagOnRails.enqueue)
        # (model_name, id, queue), or (model_name, id) for hooks that ignore queues
        custom.arity == 2 ? custom.call(name, id) : custom.call(name, id, queue)
      elsif IndexJob.set(queue: queue).perform_later(name, id) == false # Rails 7.1+ returns false when the adapter refuses the job
        not_indexed(model, id, "Its indexing job could not be queued.")
      end
    rescue StandardError => e
      # The queue backend (Redis, a database) can be down. This runs after commit,
      # so raising would show an error for a save that succeeded.
      not_indexed(model, id, "Its indexing job could not be queued (#{e.class}: #{e.message.to_s.truncate(200)}).")
    end

    # The record is already saved, so an indexing problem must not look like a failed save.
    def self.not_indexed(model, id, reason)
      RagOnRails.logger.error("[rag_on_rails] #{model.name}##{id} was saved but not indexed. #{reason} " \
                              "Afterwards run: rails \"rag:index[#{model.name}]\"")
      nil
    end

    # Called when a file is attached, replaced or removed.
    def self.attachment_changed(record_type, record_id, name)
      model = record_type.to_s.safe_constantize
      return unless model.respond_to?(:askable_files) && model.askable_files.include?(name.to_sym)

      index_later(model, record_id)
    end

    # Active Storage removes files in two ways. destroy runs callbacks; purge,
    # purge_later and detach delete the row directly, so they are wrapped too.
    module AttachmentHooks
      extend ActiveSupport::Concern

      prepended do
        after_create_commit { RagOnRails::Model.attachment_changed(record_type, record_id, name) }
        after_destroy_commit { RagOnRails::Model.attachment_changed(record_type, record_id, name) }
      end

      def purge
        super.tap { RagOnRails::Model.attachment_changed(record_type, record_id, name) }
      end

      def purge_later
        super.tap { RagOnRails::Model.attachment_changed(record_type, record_id, name) }
      end
    end

    # For record.files.detach and record.cover.detach.
    module DetachHook
      def detach(...)
        super.tap { RagOnRails::Model.attachment_changed(record.class.polymorphic_name, record.id, name) if record.persisted? }
      end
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
        override = @askable_mode || RagOnRails.indexing_override
        @askable_mode = nil
        Model.index_later(self.class, id, override)
      end

      def remove_askable_chunks
        return unless RagOnRails.setup_verified || Chunk.connection.table_exists?(Setup::TABLE)

        Indexer.chunks_for(self.class, id).delete_all
      end
    end
  end
end
