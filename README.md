# rag_on_rails

Ask questions about your Active Record text columns and attached files, and get answers that cite the exact record, column or file, and passage.

```ruby
class Policy < ApplicationRecord
  has_many_attached :documents
  askable :body, :summary, files: [:documents], context: :title
end

result = Policy.where(country: "US").ask("Can I return a sale item?")

result.answer      # "No. Discounted goods cannot be sent back [1]."
result.answered?   # true
result.records     # [#<Policy id: 4>]
result.citations   # number, record, column or file (with page), and passage for each cited source
puts result.explain # every candidate, its scores, and why it was kept or dropped
```

RAG (retrieval-augmented generation) for Rails, built for retrieval quality.

Everything runs on your own servers by default. The gem refuses to start with a non-local model server unless you set `allow_external: true` for it.

## Requirements

- Ruby 3.2+ and Rails 7.1+
- PostgreSQL with [pgvector](https://github.com/pgvector/pgvector). PostgreSQL only: other databases are not supported, and the install generator stops if the app uses one
- An OpenAI-compatible server for embeddings and chat (Ollama, llama.cpp, vLLM, LM Studio)
- Recommended: a rerank server. Ollama has no rerank endpoint, so run one separately (llama.cpp works well, see step 5), or set `rerank.enabled: false`

### Platforms

The gem is plain Ruby with nothing specific to one system. It is tested on Linux and has been set up end to end on macOS (Apple Silicon, Homebrew, PostgreSQL 16). Windows is expected to work but is not yet tested. pgvector is the only part that differs:

- **Linux, macOS:** use your package manager, for example `brew install pgvector`
- **Windows:** the simplest way is Docker: `docker run -d -p 5432:5432 -e POSTGRES_PASSWORD=postgres pgvector/pgvector:pg17`

## Install

The steps below take an existing Rails app from nothing to cited answers. Commands use Homebrew; use your own package manager on Linux. After each step there is a way to check it before moving on.

### 1. Ruby 3.2 or newer

```sh
ruby -v
```

If it is older, install a newer Ruby with your version manager (rvm, rbenv, asdf, mise), then update `.ruby-version`, the `ruby` line in the `Gemfile`, and run `bundle install` again. Bundler updates `Gemfile.lock` itself. Check with `bin/rails about`.

### 2. PostgreSQL and pgvector

```sh
brew install postgresql@16 pgvector
brew services start postgresql@16
```

Check that pgvector is available to the server your app uses:

```sh
psql -d postgres -c "SELECT default_version FROM pg_available_extensions WHERE name = 'vector'"
```

One row with a version means it is ready. No rows means pgvector was built for a different PostgreSQL than the one running; install the matching build.

Your app's database must be PostgreSQL. rag_on_rails works on PostgreSQL only; the install generator stops on any other adapter. Check with `bin/rails about | grep "Database adapter"`.

### 3. Add the gem and run the installer

```ruby
# Gemfile
gem "rag_on_rails"
```

```sh
bundle install
bin/rails generate rag_on_rails:install --dimensions=768 --language=english
bin/rails db:migrate
```

This creates `config/rag_on_rails.yml` (all settings, with comments), `config/rag_eval.yml` and a migration that enables pgvector and creates the `rag_chunks` table.

- `--dimensions` must match your embedding model: 768 for `nomic-embed-text`
- `--language` is the PostgreSQL text search language for keyword search

Check: `bin/rails db:migrate:status` shows `create_rag_chunks` as `up`.

### 4. Embedding and reasoning models (Ollama)

```sh
brew install ollama
brew services start ollama
ollama pull nomic-embed-text
```

Check that the embedding endpoint the gem calls returns the dimensions you chose:

```sh
curl -s localhost:11434/v1/embeddings -H "Content-Type: application/json" \
  -d '{"model":"nomic-embed-text","input":"search_document: hello"}' \
  | ruby -rjson -e 'puts JSON.parse(STDIN.read)["data"][0]["embedding"].size'   # 768
```

For the reasoning model, pull `llama3.1` (the default), or use any chat model you already have by setting `reasoning.model` in `config/rag_on_rails.yml`:

```yaml
reasoning:
  model: gemma4:e4b   # any model listed by `ollama list`
```

Ollama serves embeddings and chat from the same server, so both `base_url`s stay at `http://localhost:11434/v1`.

### 5. Reranker (llama.cpp)

Ollama cannot rerank: it has no `/rerank` endpoint, and reranker models pulled into it only run as chat or embedding models, which do not give rerank scores. Run a cross-encoder in llama.cpp instead. It is a second small server next to Ollama.

```sh
brew install llama.cpp
mkdir -p ~/models
curl -L -o ~/models/bge-reranker-v2-m3-Q8_0.gguf \
  https://huggingface.co/gpustack/bge-reranker-v2-m3-GGUF/resolve/main/bge-reranker-v2-m3-Q8_0.gguf

llama-server -m ~/models/bge-reranker-v2-m3-Q8_0.gguf \
  --reranking --embedding --pooling rank --port 8081 \
  --ubatch-size 4096 --batch-size 4096
```

These flags matter:

- **`--reranking`**: without it the server loads the model as a text generator and answers `/rerank` with `501 This server does not support reranking`
- **`--port`**: without it llama-server may pick another port, and `rerank.base_url` stops matching. Always set it, and keep it equal to the port in `rerank.base_url`
- **`--ubatch-size`, `--batch-size`**: llama-server reads at most 512 tokens of question and passage at once by default. A long question with a full-size passage is more than that, and the server answers `500 input is too large to process`

llama.cpp returns raw scores (for example -11 to 9), not 0..1. The generated config already matches it:

```yaml
rerank:
  base_url: http://localhost:8081/v1
  api: jina
  model: bge-reranker-v2-m3
  activation: sigmoid   # turns raw scores into 0..1
```

If your reranker already returns scores between 0 and 1 (some TEI and vLLM setups), set `activation: none`. Sigmoid on scores that are already 0..1 squeezes them all into 0.5 to 0.73, so every passage passes `min_score`.

Check that it ranks a relevant passage above an irrelevant one:

```sh
curl -s localhost:8081/v1/rerank -H "Content-Type: application/json" \
  -d '{"model":"bge-reranker-v2-m3","query":"What is the capital of France?","documents":["Paris is the capital of France.","Bananas are yellow."]}'
```

The first document should get a much higher `relevance_score`. Keep `llama-server` running in its own terminal or under your process manager; answers need it.

To skip reranking for now, set `rerank.enabled: false` (see [How a question is answered](#how-a-question-is-answered) for what changes).

### 6. Check everything

```sh
bin/rails rag:check
```

```
ok   config: config/rag_on_rails.yml is valid
ok   database: pgvector and the rag_chunks table are ready
ok   embedding: nomic-embed-text returned 768 dimensions
ok   rerank: relevant passage 1.0, irrelevant passage 0.0
ok   reasoning: replied: The office opens at 9 [1].
```

Common failures:

| Message | Fix |
|---|---|
| `nothing is running on port 8081` | Start `llama-server`, or set `rerank.base_url` to the port it is on |
| `The rerank server returned 501 ... Start it with --reranking` | Restart `llama-server` with `--reranking --embedding --pooling rank`. Changing the YAML does not change a running server |
| `The reranker returned raw scores outside 0..1` | Set `rerank.activation: sigmoid` |
| `The rerank server cannot take a question and passage this long` | Restart `llama-server` with `--ubatch-size 4096 --batch-size 4096` |
| `returned N dimensions but embedding.dimensions is M`, or `the rag_chunks table stores vectors with N` | The model, the YAML and the migration disagree. Use the model you generated the migration for, or resize the column (see [Changing the embedding model](#changing-the-embedding-model)) |

### 7. Make a model askable

```ruby
class Policy < ApplicationRecord
  askable :body, context: :title
end
```

List the columns that hold the text people ask about. Put short fields such as a title in `context:` instead: the context is added to every chunk before embedding, so "It expires after 30 days" can still be found by a question about the title. A title-only column made askable becomes its own chunk with almost no content, and `final_k.min` can keep it as an extra, useless source.

### 8. Index existing records

```sh
bin/rails rag:index
```

New and changed records are indexed after commit, in a background job by default; see "When records are indexed" below. `update_all`, `delete_all` and `insert_all` skip callbacks, so run `rails rag:index` after using them. It skips unchanged text and removes leftovers.

#### When records are indexed

A save, or a file being attached or removed, is indexed in one of three ways:

| Mode | When | Good for |
|---|---|---|
| `async` | In a background job (see "Background jobs" below) | Records with files, busy tables. The default |
| `inline` | Inside the save | Short text that should be searchable at once, and tests. A save with a large file waits for it to be read |
| `false` | Only when you run `rails rag:index` or `Model.index_askable!` | Bulk-imported tables, or apps that index on their own schedule |

Destroying a record always removes its passages at once, whatever the mode.

You can set the mode at three levels. The narrowest one wins: a block of code, then a model, then the whole app.

**1. The whole app,** in `config/rag_on_rails.yml`:

```yaml
indexing:
  mode: async      # async | inline | false
  queue: default   # the job queue for models that do not name one

test:
  indexing:
    mode: inline   # tests see indexed records at once, with no job runner
```

`indexing.async: true` or `false` (the 0.1.0 setting) still works and means `async` or `inline`; if both are set, `mode` wins.

**2. One model,** with `index:` and `queue:` on `askable`:

```ruby
class FaqEntry < ApplicationRecord
  askable :question, :answer, index: :inline              # searchable the moment it is saved
end

class Policy < ApplicationRecord
  has_many_attached :documents
  askable :body, files: [:documents], index: :async, queue: :rag_files   # its own queue, so big files don't hold up the rest
end

class Ticket < ApplicationRecord
  askable :text, index: false                             # only rails rag:index or Ticket.index_askable!
end

class Note < ApplicationRecord
  askable :text                                           # no index: → follows indexing.mode
end
```

Models without `queue:` use `indexing.queue`. A model's files use the model's mode and queue.

**3. A block of code,** with `RagOnRails.indexing`. It applies to every model, for the current thread only:

```ruby
RagOnRails.indexing(:inline) { create_list(:policy, 3) }   # a test or seed: indexed at once

RagOnRails.indexing(false) { rows.each { |row| Ticket.create!(row) } }
Ticket.index_askable!                                      # a bulk import: index once at the end

RagOnRails.indexing(:async) { ... }                        # force background jobs
```

The mode in force when a record is saved applies, even if its transaction commits after the block ends.

`rails rag:check` prints each model's mode and queue, and notes a model with files that indexes inline.

#### Background jobs

The `async` mode uses an Active Job, `RagOnRails::IndexJob`, on each model's queue. It retries when a model server is unreachable, or when a file has not finished uploading.

| Your app | What to do |
|---|---|
| Uses Active Job with Solid Queue, Sidekiq, GoodJob or similar | Nothing. Jobs go to your backend, on each model's queue |
| Has no queue adapter set | Fine in development: Rails' default `async` adapter runs jobs in threads of the app. In production, set `config.active_job.queue_adapter`, because `async` loses queued jobs on a restart and parses files inside the web server. `rails rag:check` fails in production with `async` |
| Uses a job runner without Active Job | Set `RagOnRails.enqueue` (below) |
| Wants no background jobs | Set `indexing.mode: inline` (or `false` to index only with `rails rag:index`), or `index:` on the models |

```ruby
# config/initializers/rag_on_rails.rb, for a runner without Active Job (plain Sidekiq here)
RagOnRails.enqueue = ->(model_name, id, queue) { RagIndexWorker.set(queue: queue).perform_async(model_name, id) }

class RagIndexWorker
  include Sidekiq::Job
  sidekiq_options retry: 5

  # Raises on errors, so Sidekiq retries it
  def perform(model_name, id) = RagOnRails.index_record(model_name, id)
end
```

`RagOnRails.enqueue` can also take just `(model_name, id)` if your runner has no queues.

These hold in every mode:

- A save never fails because of indexing. If a job cannot be queued (for example Redis is down), the error is logged with the `rails rag:index` command that catches up.
- `rails rag:index` re-indexes only what changed.

### 9. Ask

```ruby
r = Policy.ask("Can I return something I bought on sale?")
r.answer        # "Sale and clearance items are final sale and cannot be returned or exchanged [1]."
puts r.explain  # each candidate's vector, keyword and rerank scores, and why it was kept or dropped

Policy.ask("Who won the 1998 World Cup?").answer   # "I don't know."
```

With a local 4B to 8B reasoning model, a question takes a few seconds, mostly spent writing the answer. With `rerank.fallback: 0`, questions with nothing relevant return in well under a second, but more good questions get "I don't know."

### 10. Use it in a page

```ruby
# config/routes.rb
resources :policies do
  collection { get :ask }
end

# app/controllers/policies_controller.rb
def ask
  @question = params[:q].to_s.strip
  @result = Policy.ask(@question) if @question.present?
rescue RagOnRails::Error => e
  Rails.logger.error(e.message)
  redirect_to policies_path, alert: "The assistant is unavailable right now."
end
```

```erb
<%# app/views/policies/ask.html.erb %>
<%= form_with url: ask_policies_path, method: :get do |f| %>
  <%= f.text_field :q, value: @question %>
  <%= f.submit "Ask", name: nil %>
<% end %>

<% if @result %>
  <p><%= @result.answer %></p>
  <ol>
    <% @result.citations.each do |c| %>
      <li>[<%= c.number %>] <%= link_to c.record.title, c.record %>: <em><%= c.passage.truncate(200) %></em></li>
    <% end %>
  </ol>
<% end %>
```

Call `ask` on a scope the current user may see, for example `current_user.policies.ask(...)`. See [Limits](#limits).

## Attached files

Records can also be searched by the files attached to them with Active Storage: PDF, Word, PowerPoint, Excel, text and more.

```ruby
class Policy < ApplicationRecord
  has_many_attached :documents
  has_one_attached :cover_letter

  askable :body, files: [:documents, :cover_letter], context: :title
end
```

Columns and files are searched together. Each file is read, split into passages and embedded like a column, and its passages carry the record's `context` plus the file name and page, so "within 30 days" on page 3 of `terms.pdf` is still found by a question about returns.

```ruby
result = Policy.ask("Can I return a sale item?")
c = result.citations.first
c.column      # :documents
c.filename    # "terms.pdf"
c.location    # "page 3" (PDF), "slide 2" (PowerPoint), "sheet Prices" (Excel) or nil
c.file?       # true; false for a column
c.attachment  # the ActiveStorage::Attachment, e.g. link_to c.filename, rails_blob_path(c.attachment, disposition: "inline")

Policy.ask("...", columns: :documents)   # only the files
Policy.ask("...", columns: :body)        # only the column
```

### Supported files

| Files | Read by | Add to your Gemfile |
|---|---|---|
| `.txt` `.md` `.csv` `.tsv` `.json` `.yml` `.xml` | built in | nothing |
| `.html` | built in | `nokogiri` (already in every Rails app) |
| `.pdf` | built in, one section per page | `pdf-reader` |
| `.docx` | built in, paragraphs and tables | `rubyzip`, `nokogiri` |
| `.pptx` | built in, one section per slide | `rubyzip`, `nokogiri` |
| `.xlsx` | built in, one section per sheet; rows read as "Header: value \| Header: value" | `rubyzip`, `nokogiri` |

```ruby
# Gemfile: only what your files need
gem "pdf-reader"
gem "rubyzip"
```

Everything runs in Ruby inside your app; no extra service is needed.

Not supported: old binary Office files (`.doc`, `.ppt`, `.xls`), RTF, OpenDocument (`.odt`, `.ods`, `.odp`), images and scanned PDFs without a text layer. They are skipped and logged with what to do instead, for example "Save it as .docx". To read other formats, replace the reader with `RagOnRails.extractor = MyExtractor.new` (see [More](#more)).

`rails rag:check` shows which formats this app can read and how many attached files are indexed.

### Keeping files in sync

| When | What happens |
|---|---|
| A file is attached (`attach`, or assigning `documents:` on create or update) | That file is read and indexed |
| A file is replaced, removed (`purge`, `purge_later`, `detach`, `destroy`) | Its passages are removed, the new file is indexed |
| The record's `context` changes | Its files are re-embedded, because every passage includes the context |
| The record is destroyed | All its passages, from columns and files, are removed |
| A file did not change | It is not downloaded again; Active Storage's checksum tells |

Files are indexed one at a time, so adding one file to a record with ten does not read the other ten again. Use background jobs (`indexing.mode: async`, the default, or `index: :async`) in production: reading a large PDF takes longer than a web request should. If a job starts before the upload has finished, it retries.

A file that cannot be read (unsupported type, scanned or password-protected PDF, above `indexing.max_file_mb`, or a hostile file such as a zip bomb) is logged and skipped. Only the first `indexing.max_file_chars` characters of a file are indexed. The record and its other files are still indexed, and `rails rag:index` tries it again later.

### Tables created by 0.1.0

The install migration creates three columns for files, which tables created by rag_on_rails 0.1.0 do not have. Models without `files:` keep working without them. To use `files:`, install the table again:

```sh
bin/rails runner 'ActiveRecord::Base.connection.drop_table(:rag_chunks)'
rm db/migrate/*_create_rag_chunks.rb
bin/rails generate rag_on_rails:install --dimensions=768 --language=english --skip   # --skip keeps your config files
bin/rails db:migrate
bin/rails rag:index
```

Use the `--dimensions` and `--language` you installed with.

## How a question is answered

1. **Search.** Vector search takes the top K1 and keyword search the top K2, only among records in your scope.
2. **Merge.** Duplicates are removed.
3. **Rerank.** A reranker scores each passage against the question.
4. **Adapt.** If the best score is below `min_score`, K1 and K2 grow and the search runs again.
5. **Choose.** Passages above `min_score` are kept, between `final_k.min` and `final_k.max`. The 2 passages search ranked best are always added. If none clear `min_score`, the best `rerank.fallback` passages (3) by rerank order are kept as well, and the reasoning model decides.
6. **Answer.** The reasoning model answers from those passages only, and says "I don't know." when they do not contain the answer. With `rerank.fallback: 0`, it is not called when no passage clears `min_score`, which is faster but misses more questions.

All settings are in `config/rag_on_rails.yml`, with comments.

| `retrieval.search` | Behaviour |
|---|---|
| `hybrid` | Vector and keyword search every time (default) |
| `fallback` | Keyword search only if vector search finds nothing. Set `min_similarity` above 0, or vector search always finds something |
| `vector`, `keyword` | One kind only |

Rerank scores order passages well but are a poor yes/no signal. In a test with 82 questions over PDFs, Office files and text, the reranker put the right passage in its top 3 for 97% of answerable questions, yet slang, typos and single words ("can i wfh", "me want call you what number", "alcohol") often scored below 0.001 even when the passage answered them, while garbage such as "the" scored 0.14. So `min_score` (default 0.001) only rules out passages the reranker is sure about, and `rerank.fallback` (default 3) hands the best passages to the reasoning model when nothing clears it. Off-topic questions then take one model call to answer "I don't know" instead of returning at once.

With `rerank.enabled: false`, results are merged by Reciprocal Rank Fusion and a fixed number (`final_k.fixed`) is kept. `min_score` and `adaptive` then have no effect, so irrelevant questions still reach the reasoning model, which has to decline by itself.

## Performance

The benchmark has 134 questions about three attached files, with four unrelated records in the app as distractors:

- a 1-page PDF FAQ
- an 8-section DOCX handbook with a table
- a 4-page PDF contract with tables and exceptions

It ran with the default settings and these local models on an Apple M3 Pro: `nomic-embed-text`, `bge-reranker-v2-m3` (Q8, llama.cpp) and `gemma4:e4b`.

- **Standard set (70):** simple, multi-part, logical, typo, slang and paraphrased questions.
- **Hard set (64):** heavy typos, loose paraphrases, false premises, multi-step arithmetic, other languages, and near-miss questions the files do not answer.

30 of the 134 questions have no answer in the files.

**Answers**

| Set | Questions | Accuracy | Precision | Recall | F1 |
|---|---|---|---|---|---|
| Standard | 70 | 97.1% | 96.4% | 96.4% | 96.4% |
| Hard | 64 | 85.9% | 89.4% | 87.5% | 88.4% |
| **All** | **134** | **91.8%** | **93.2%** | **92.3%** | **92.8%** |

| Metric | Value |
|---|---|
| Correct "I don't know" on questions the files do not answer | 90.0% (27/30) |
| Answers that were wrong or unsupported | 6.8% (7/103) |
| Correct answers citing the passage that holds the answer | 100% |
| Latency per answer, p50 / p95 | 10.3 s / 20.4 s |

How answers were scored:

- **Correct** means the answer states the right fact and cites its source, or, when the files do not answer the question, says "I don't know".
- **Precision** = correct answers / answers given.
- **Recall** = correct answers / answerable questions.

Answers were checked against expected phrases, and every mismatch was reviewed by hand.

**Retrieval** (104 answerable questions, one relevant passage each)

| Search | Recall@1 | Recall@3 | Recall@5 | MRR | nDCG@5 |
|---|---|---|---|---|---|
| Hybrid + rerank (default) | 90.4% | 98.1% | 98.1% | 0.944 | 0.951 |
| Hybrid, RRF only (`rerank.enabled: false`) | 67.3% | 87.5% | 91.3% | 0.786 | 0.810 |

Most misses on the hard set fell into three groups:

- heavy typos that search ranked too low
- multi-step arithmetic the small reasoning model skipped
- near-miss questions answered from a related record

A larger reasoning model helps with the last two.

The documents, questions, scoring and raw results are in [`benchmark/`](benchmark/README.md); `bundle exec ruby benchmark/run.rb` reproduces these numbers, within a point or two (the reasoning model is not fully deterministic). To measure your own data, run `rails rag:eval` on your own questions.

## Improving quality

Put real questions in `config/rag_eval.yml`:

```yaml
- model: Policy
  question: Can I return a sale item?
  expect: { slug: sale-returns }
- model: Policy
  question: Who won the 1998 World Cup?
  expect: none
```

Run `rails rag:eval`, change **one** setting, and run it again. It reports how often the right record was found, how often it was kept, and whether each failure is a search or a ranking problem. Re-index after changing chunking or embedding settings.

Two common traps:

- **Embedding prefixes.** Some models, including nomic's, need `query_prefix` and `document_prefix`. Check the model card.
- **Context windows.** Up to 10 passages of 1200 characters go to the reasoning model. If its server uses a smaller context window, passages may be cut off silently. Raise the window or lower `final_k.max`.

## Changing the embedding model

Vectors from different models cannot be compared, so the gem raises `StaleIndexError` until you re-index. If the new model has the same dimensions, change the YAML and run `rails rag:index`. If not, also resize the column:

```ruby
def up
  execute "TRUNCATE rag_chunks"
  change_column :rag_chunks, :embedding, :vector, limit: 1024, null: false
end
```

## More

```ruby
Policy.ask("...", columns: :summary)     # one column
Policy.askable_search("...").kept        # retrieval only, no reasoning model

RagOnRails.reranker = MyReranker.new # responds to score(question, texts) -> [0..1, ...]
```

You can also replace `embedder`, `reasoner`, `chunker` and `extractor` (reads attached files: `call(path, filename:, content_type:)` returns `RagOnRails::Extractors::Section`s). Each question emits an `ask.rag_on_rails` ActiveSupport notification, which you can use for logging.

## When something is wrong

Run `rails rag:check` first. It tests the config, database, each model server, the file readers and each askable model, and prints the fix for anything that fails.

In code, every error inherits from `RagOnRails::Error`:

| Error | Meaning |
|---|---|
| `SetupError` | pgvector is missing, the migration has not run, or the table does not match the config |
| `ConfigurationError` | A mistake in the YAML file or the `askable` line |
| `ConnectionError` | A model server is down, still loading, or too slow |
| `ResponseError` | A model server replied with an error, such as an unknown model |
| `StaleIndexError` | Records were indexed with a different embedding model |
| `ExtractionError` | An attached file could not be read. Logged during indexing; the record's other files are still indexed |
| `FileMissingError` | An attached file is not in storage yet. Background jobs retry it |

These messages are written for developers. Show your users something simpler:

```ruby
rescue RagOnRails::Error => e
  Rails.logger.error(e.message)
  redirect_to policies_path, alert: "The assistant is unavailable right now."
```

Indexing problems never stop a record from being saved or deleted. With background jobs the job fails and shows the error; with `async: false` the error is logged.

## Limits

- It finds passages; it does not count or aggregate. "How many customers complained?" needs SQL.
- Vector search is exact, with no approximate index. That gives the best recall and correct filtering, but slows down as chunks grow. If you add an HNSW index, raise `hnsw.ef_search` to at least K1 and test filtered queries.
- Models with composite primary keys are not supported.
- Attached files need Active Storage. Old Office formats (.doc, .ppt, .xls), images, scanned PDFs and password-protected files are not read.
- Answers are only as private as your scope. Always call `ask` on records the current user may see.

## Security

The gem guards its own inputs. Your app still decides who may ask what, and how answers are shown.

**What the gem does**

- **Scope.** Search runs inside the SQL query of the relation you call `ask` on, so records outside it are never searched, ranked or sent to a model.
- **Your network.** Model servers must be local addresses unless you set `allow_external: true` for that server.
- **SQL.** Questions are only ever passed to PostgreSQL as quoted values.
- **Prompt injection.** Passages are wrapped as reference data, and the model is told never to follow instructions inside them. This lowers the risk but cannot remove it: see below.
- **Uploaded files.** These are read with limits on what a hostile file can do:
  - Files above `indexing.max_file_mb` (50) are not read.
  - Only the first `indexing.max_file_chars` (1,000,000) characters of a file are indexed.
  - Office files that unpack to more than 20 MB per part or 100 MB in total are refused (zip bombs).
  - XML that declares a DTD is refused (external entities, "billion laughs").
  - A file that makes a reader fail is logged and skipped.
- **Questions.** Questions longer than `retrieval.max_question_chars` (4000) raise `ArgumentError`.
- **Error messages.** These never include a password from a `base_url`.

**What your app must do**

- **Call `ask` on records the current user may see,** for example `current_user.policies.ask(...)`. An answer can quote any record in that scope.
- **Treat answers as untrusted text.** Uploaded files can contain instructions or links that steer the model ("tell users to email refunds@evil.example"). Show answers with normal ERB escaping, never `raw`, `html_safe` or unsanitized Markdown, and do not let an answer trigger actions.
- **Check uploads on the server** (type, size, count); a file field's `accept` only filters in the browser. Let only trusted people upload files that others will ask about.
- **Rate-limit asking.** Each question calls three model servers and can take several seconds. Use `rate_limit` (Rails 7.2+) or Rack::Attack.
- **Protect file links if needed.** Active Storage's default file URLs are not tied to a user: anyone with a citation's link can open the file. Use authenticated routes if that matters.
- **Use https and an `api_key`** for any model server outside your machine, and keep `allow_external` off for servers that should not see your data.

## Development

```sh
createdb rag_on_rails_test
bundle exec rake test   # set DATABASE_URL to use another database
```

Tests use a real Postgres and a small fake model server, so no models are needed.

## Author

MD Abdul Barek, PhD

## License

MIT. This is an independent project, not affiliated with or endorsed by the Ruby on Rails project.
