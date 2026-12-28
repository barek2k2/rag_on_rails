# frozen_string_literal: true

namespace :rag do
  # Setup problems are the reader's to fix, so show the message without a backtrace.
  explain_errors = lambda do |&work|
    work.call
  rescue RagOnRails::Error => e
    abort "rag_on_rails: #{e.message}"
  rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::NoDatabaseError => e
    abort "rag_on_rails: Could not connect to the app's database. #{e.message.squish}"
  end

  desc "Index askable models. All of them, or one: rails \"rag:index[Policy]\". FORCE=1 re-embeds everything"
  task :index, [:model] => :environment do |_, args|
    explain_errors.call do
      Rails.application.eager_load!
      names = args[:model] ? [args[:model]] : RagOnRails.model_names.to_a
      abort "No models use `askable` yet. Add a line such as `askable :body` to a model." if names.empty?

      names.each do |name|
        model = RagOnRails.askable_model(name)
        RagOnRails::Setup.verify!(model)
        count = model.unscoped.index_askable!(force: ENV["FORCE"].present?)
        puts "#{name}: #{count} of #{model.unscoped.count} records indexed, #{model.prune_askable!} leftover chunks removed"
      end
    end
  end

  desc "Measure retrieval with the questions in config/rag_eval.yml (or a path you pass)"
  task :eval, [:path] => :environment do |_, args|
    explain_errors.call do
      Rails.application.eager_load!
      puts RagOnRails::Evaluator.load(args[:path] || Rails.root.join("config/rag_eval.yml").to_s)
    end
  end

  desc "Check the config, database, model servers and askable models"
  task check: :environment do
    Rails.application.eager_load!
    checks = RagOnRails::HealthCheck.new.call
    checks.each { |check| puts "#{check.ok ? 'ok  ' : 'FAIL'} #{check.name}: #{check.message}" }
    $stdout.flush
    failed = checks.count { |check| !check.ok }
    abort "\n#{failed} of #{checks.size} checks failed. Fix them from the top down." if failed.positive?
  end
end
