# rag_on_rails

Ask questions about your Active Record text columns and get answers that cite the exact record, column and passage.

```ruby
class Policy < ApplicationRecord
  askable :body, :summary, context: :title
end

result = Policy.where(country: "US").ask("Can I return a sale item?")

result.answer      # "No. Discounted goods cannot be sent back [1]."
result.answered?   # true
result.records     # [#<Policy id: 4>]
result.citations   # number, record, column and passage for each cited source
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
  --reranking --embedding --pooling rank --port 8081
```

Both flags matter:

- **`--reranking`**: without it the server loads the model as a text generator and answers `/rerank` with `501 This server does not support reranking`
- **`--port`**: without it llama-server may pick another port, and `rerank.base_url` stops matching. Always set it, and keep it equal to the port in `rerank.base_url`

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

New and changed records are indexed by a background job after commit. In development Rails runs jobs inside the app process, so no worker is needed; in production set `config.active_job.queue_adapter`, or `indexing.async: false`. `update_all`, `delete_all` and `insert_all` skip callbacks, so run `rails rag:index` after using them. It skips unchanged text and removes leftovers.

### 9. Ask

```ruby
r = Policy.ask("Can I return something I bought on sale?")
r.answer        # "Sale and clearance items are final sale and cannot be returned or exchanged [1]."
puts r.explain  # each candidate's vector, keyword and rerank scores, and why it was kept or dropped

Policy.ask("Who won the 1998 World Cup?").answer   # "I don't know." (the reasoning model is not called)
```

With a local 4B to 8B reasoning model, an answered question takes a few seconds, mostly spent writing the answer. Questions with nothing relevant return in well under a second.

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

## How a question is answered

1. **Search.** Vector search takes the top K1 and keyword search the top K2, only among records in your scope.
2. **Merge.** Duplicates are removed.
3. **Rerank.** A reranker scores each passage against the question.
4. **Adapt.** If the best score is below `min_score`, K1 and K2 grow and the search runs again.
5. **Choose.** Passages above `min_score` are kept, between `final_k.min` and `final_k.max`.
6. **Answer.** The reasoning model answers from those passages only. If none are relevant it is not called, and the answer is "I don't know."

All settings are in `config/rag_on_rails.yml`, with comments.

| `retrieval.search` | Behaviour |
|---|---|
| `hybrid` | Vector and keyword search every time (default) |
| `fallback` | Keyword search only if vector search finds nothing. Set `min_similarity` above 0, or vector search always finds something |
| `vector`, `keyword` | One kind only |

With `rerank.enabled: false`, results are merged by Reciprocal Rank Fusion and a fixed number (`final_k.fixed`) is kept. `min_score` and `adaptive` then have no effect, so irrelevant questions still reach the reasoning model, which has to decline by itself.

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

You can also replace `embedder`, `reasoner` and `chunker`. Each question emits an `ask.rag_on_rails` ActiveSupport notification, which you can use for logging.

## When something is wrong

Run `rails rag:check` first. It tests the config, database, each model server and each askable model, and prints the fix for anything that fails.

In code, every error inherits from `RagOnRails::Error`:

| Error | Meaning |
|---|---|
| `SetupError` | pgvector is missing, the migration has not run, or the table does not match the config |
| `ConfigurationError` | A mistake in the YAML file or the `askable` line |
| `ConnectionError` | A model server is down, still loading, or too slow |
| `ResponseError` | A model server replied with an error, such as an unknown model |
| `StaleIndexError` | Records were indexed with a different embedding model |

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
- Answers are only as private as your scope. Always call `ask` on records the current user may see.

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
