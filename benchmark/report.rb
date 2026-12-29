# frozen_string_literal: true

# Prints the metrics, as Markdown tables, from benchmark/results/*.jsonl:  ruby benchmark/report.rb
#
# A question is correct when the answer has the expected phrases (questions/*.yml) or, for a
# question the files do not answer, when the reply is "I don't know."
#   TP  answerable, answered correctly
#   FP  answered wrongly, or answered a question the files do not answer
#   FN  answerable, but the reply was "I don't know."
#   TN  not answerable, and the reply was "I don't know."
# Accuracy = (TP + TN) / all, Precision = TP / answers given, Recall = TP / answerable questions.
require "json"

DIR = ENV.fetch("RESULTS_DIR", File.join(__dir__, "results"))
SETS = %w[standard hard].select { |set| File.exist?(File.join(DIR, "#{set}.jsonl")) }
abort "No results in #{DIR}. Run benchmark/run.rb first." if SETS.empty?

ROWS = SETS.to_h { |set| [set, File.readlines(File.join(DIR, "#{set}.jsonl")).map { |line| JSON.parse(line) }] }
ALL = ROWS.values.flatten

def pct(value) = format("%.1f%%", 100 * value)
def ratio(n, d) = d.zero? ? 0.0 : n.to_f / d

def answer_scores(rows)
  rows = rows.reject { |r| r["error"] }
  tp = rows.count { |r| r["answerable"] && r["correct"] }
  tn = rows.count { |r| !r["answerable"] && r["correct"] }
  given = rows.count { |r| r["answered"] }
  answerable = rows.count { |r| r["answerable"] }
  precision = ratio(tp, given)
  recall = ratio(tp, answerable)
  f1 = precision + recall > 0 ? 2 * precision * recall / (precision + recall) : 0.0
  { n: rows.size, accuracy: ratio(tp + tn, rows.size), precision: precision, recall: recall, f1: f1,
    tp: tp, tn: tn, given: given, answerable: answerable }
end

def retrieval_scores(rows, key)
  rows = rows.select { |r| r["answerable"] && !r["error"] }
  ranks = rows.map { |r| r[key] }
  {
    r1: ratio(ranks.count { |x| x && x <= 1 }, rows.size), r3: ratio(ranks.count { |x| x && x <= 3 }, rows.size),
    r5: ratio(ranks.count { |x| x && x <= 5 }, rows.size),
    mrr: ranks.sum { |x| x ? 1.0 / x : 0 } / rows.size,
    ndcg5: ranks.sum { |x| x && x <= 5 ? 1 / Math.log2(x + 1) : 0 } / rows.size
  }
end

meta = File.exist?(File.join(DIR, "meta.json")) ? JSON.parse(File.read(File.join(DIR, "meta.json"))) : {}
puts "Models: #{meta.values_at('embedding', 'rerank', 'reasoning').join(', ')} (gem #{meta['gem']}, #{meta['date']})" if meta.any?
errors = ALL.count { |r| r["error"] }
puts "Errors: #{errors} (left out of the scores)" if errors.positive?

puts "\n| Set | Questions | Accuracy | Precision | Recall | F1 |\n|---|---|---|---|---|---|"
groups = ROWS.map { |set, rows| [set.capitalize, rows] }
groups << ["**All**", ALL] if ROWS.size > 1
groups.each do |name, rows|
  s = answer_scores(rows)
  puts "| #{name} | #{s[:n]} | #{pct(s[:accuracy])} | #{pct(s[:precision])} | #{pct(s[:recall])} | #{pct(s[:f1])} |"
end

s = answer_scores(ALL)
ok = ALL.reject { |r| r["error"] }
unanswerable = ok.count { |r| !r["answerable"] }
correct_answers = ok.select { |r| r["answerable"] && r["correct"] }
seconds = ok.filter_map { |r| r["seconds"] }.sort
quantile = ->(q) { seconds[[(q * seconds.size).ceil - 1, 0].max] }
puts "\n| Metric | Value |\n|---|---|"
puts "| Correct \"I don't know\" on questions the files do not answer | #{pct(ratio(s[:tn], unanswerable))} (#{s[:tn]}/#{unanswerable}) |"
puts "| Answers that were wrong or unsupported | #{pct(ratio(s[:given] - s[:tp], s[:given]))} (#{s[:given] - s[:tp]}/#{s[:given]}) |"
puts "| Correct answers citing the passage that holds the answer | #{pct(ratio(correct_answers.count { |r| r['cited_evidence'] }, correct_answers.size))} |"
puts "| Latency per answer, p50 / p95 | #{quantile.(0.5).round(1)} s / #{quantile.(0.95).round(1)} s |"

answerable = ok.count { |r| r["answerable"] }
puts "\nRetrieval (#{answerable} answerable questions, one relevant passage each)"
puts "\n| Search | Recall@1 | Recall@3 | Recall@5 | MRR | nDCG@5 |\n|---|---|---|---|---|---|"
{ "Hybrid + rerank (default)" => "rerank_rank", "Hybrid, RRF only (`rerank.enabled: false`)" => "rrf_rank" }.each do |name, key|
  r = retrieval_scores(ALL, key)
  puts "| #{name} | #{pct(r[:r1])} | #{pct(r[:r3])} | #{pct(r[:r5])} | #{format('%.3f', r[:mrr])} | #{format('%.3f', r[:ndcg5])} |"
end

puts "\n| Category | Correct |\n|---|---|"
ok.group_by { |r| r["category"] }.each { |category, rows| puts "| #{category} | #{rows.count { |r| r['correct'] }}/#{rows.size} |" }

puts "\nNot correct:"
ok.reject { |r| r["correct"] }.each do |r|
  puts "- [#{r['set']} #{r['i'] + 1}, #{r['category']}] #{r['question']}\n    -> #{r['answer'][0, 200]} (rerank rank #{r['rerank_rank'].inspect})"
end
ALL.select { |r| r["error"] }.each { |r| puts "- ERROR [#{r['set']} #{r['i'] + 1}] #{r['question']}: #{r['error']}" }
