# Changelog

## 0.1.1 (unreleased)

- Search attached files: `askable :body, files: [:documents], context: :title` for `has_one_attached` and `has_many_attached`
- Built-in readers for txt, md, csv, json, html, pdf (pdf-reader), docx, pptx and xlsx (rubyzip, nokogiri), with page, slide and sheet in citations
- Everything runs in Ruby, with no extraction server. Old .doc/.ppt/.xls, RTF, OpenDocument and scanned PDFs are skipped and logged, with the format to save as instead
- Files stay in sync on attach, replace, `purge`, `purge_later`, `detach` and destroy. Unchanged files are skipped by checksum, and each file is indexed on its own
- Citations have `filename`, `location`, `file?` and `attachment`; `explain` shows the file and page
- `rails rag:check` reports which file types the app can read and how many attached files are indexed
- `indexing.max_file_mb` (default 50): larger files are skipped and logged
- `rerank.min_score` default lowered from 0.3 to 0.001. Rerank scores are low for conversational questions ("whats the refund method") even when the passage answers them, so 0.3 dropped good passages; the reasoning model now judges anything the reranker does not rule out
- `rerank.fallback` (default 3): the 2 passages search ranked best always reach the reasoning model, and when no passage clears `min_score`, so do the best 3 by rerank order. The model decides. Fixes slang, typos and single-word questions ("can i wfh", "alcohol"). `0` restores the immediate "I don't know"
- The reasoning model may answer from a rule that settles the question in other words ("Can I return items after 60 days?" from a 30-day limit)
- Searching and reranking use the first 1000 characters of a question, so very long questions no longer exceed the rerank server's limit; the model still gets the whole question
- `rails rag:check` tests the reranker with the longest question and passage the gem sends, and the error for llama-server's 512-token default says to start it with `--ubatch-size 4096 --batch-size 4096`
- `rails rag:eval` counts an `expect: none` question as correct when no passage clears `min_score`
- New install migrations add `attachment_id`, `filename` and `location` to `rag_chunks`. Tables from 0.1.0 keep working for models without `files:`
- Security: Office files that unpack to more than 20 MB per part or 100 MB in total are refused (a 145 KB upload could take close to 1 GB of memory before), and XML that declares a DTD is refused
- Security: `indexing.max_file_chars` (default 1,000,000) caps the text indexed from one file, and `retrieval.max_question_chars` (default 4000) caps question length
- Security: numeric host names such as `http://134744072` no longer count as local addresses; they resolve to public IPs
- Security: error messages leave out a password in a `base_url`
- A reader that fails on a malformed file skips that file instead of stopping the record from being indexed
- `indexing.mode: async | inline | false` sets when records are indexed app-wide: in a background job, inside the save, or only by `rails rag:index`. `indexing.async: true/false` still works; `mode` wins if both are set
- `askable ..., index: :async | :inline | false` sets it for one model, and `queue:` gives a model its own job queue (else `indexing.queue`)
- `RagOnRails.indexing(mode) { ... }` overrides every model inside a block, for tests, seeds and bulk imports
- `rails rag:check` prints each model's mode and queue, and notes when a model with files indexes inline
- Background jobs: `RagOnRails.enqueue` sends indexing to a job runner other than Active Job, with the queue name, and its worker calls `RagOnRails.index_record(model_name, id)`
- A save no longer raises when the indexing job cannot be queued (for example Redis is down). The error is logged with the `rails rag:index` command that catches up
- `rails rag:check` shows where indexing runs, and fails in production on Active Job's `async` adapter, which loses queued jobs on restart
- The index job only loads askable models from the queued model name
- README: a Security section on what the gem guards and what the app must do
- README: a Performance section with accuracy, precision, recall, F1 and retrieval metrics from a 134-question benchmark

## 0.1.0 (2026-12-28)

- First version
- Setup checks and error messages that say how to fix the problem
- Step-by-step install guide in the README: Ruby, PostgreSQL and pgvector, Ollama, a llama.cpp reranker, and the common `rails rag:check` failures
- The generated `config/rag_on_rails.yml` sets `rerank.activation: sigmoid`, because llama.cpp returns raw scores outside 0..1
- Tests for the install generator and for `rails rag:check` rerank failures (server started without `--reranking`, raw scores, a model that is not a reranker)
