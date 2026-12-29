# Benchmark

The numbers in the main README's "Performance" section come from this folder. It is in the repository only, not in the published gem.

| Path | What it is |
|---|---|
| `documents/` | The three files: a 1-page PDF FAQ, an 8-section DOCX handbook with a table, and a 4-page PDF contract with tables and exceptions. `make_documents.rb` is how they were made |
| `distractors.yml` | Four unrelated records (returns, shipping, warranty, privacy) indexed next to them |
| `questions/standard.yml` | 70 questions: simple, medium, complex, logical, typos, slang, paraphrased, and 14 the files do not answer |
| `questions/hard.yml` | 64 questions: heavy typos, loose paraphrase, false premises, confused wording, multi-step arithmetic, negation, other languages, and 16 near-miss questions the files do not answer |
| `config.yml` | The gem's defaults with the published models |
| `run.rb` | Indexes everything and asks every question; writes `results/*.jsonl` |
| `report.rb` | Prints the metrics as Markdown tables |
| `results/` | The run behind the published numbers |

## Run it

You need PostgreSQL with pgvector, and the three model servers from the main README's install steps. Start the reranker with `--ubatch-size 4096 --batch-size 4096`.

```sh
bundle install
bundle exec ruby benchmark/run.rb      # about 45 minutes on an Apple M3 Pro; `standard` or `hard` runs one set
ruby benchmark/report.rb
```

`run.rb` uses its own database, `postgresql:///rag_on_rails_benchmark`. It creates the database and wipes it on every run. Set `DATABASE_URL` to use another one.

To use other servers or models, set these variables:

- `EMBEDDING_URL`, `EMBEDDING_MODEL`, `EMBEDDING_DIMENSIONS`
- `REASONING_URL`, `REASONING_MODEL`
- `RERANK_URL`

```sh
RERANK_URL=http://localhost:9931/v1 REASONING_MODEL=qwen3:14b bundle exec ruby benchmark/run.rb
```

For each question it records:

- where the passage holding the answer ranked, with and without the reranker
- whether that passage reached the reasoning model
- the answer, whether it is correct, and how long it took

## Scoring

An answer is correct when it contains every group of expected phrases in `answer:` and none in `reject:`. A question with `answer: null` is not answered by the files, so only "I don't know." is correct. The phrases were written so that the automatic score matches a manual review of every answer. Read the wrong ones in the report anyway: a correct answer can still be phrased in a way the keys did not expect.

| | |
|---|---|
| TP | answerable, answered correctly |
| FP | answered wrongly, or answered a question the files do not answer |
| FN | answerable, but the reply was "I don't know." |
| TN | not answerable, and the reply was "I don't know." |
| Accuracy | (TP + TN) / all questions |
| Precision | TP / answers given |
| Recall | TP / answerable questions |
| F1 | harmonic mean of precision and recall |
| Recall@k | the passage holding the answer is among the first k |
| MRR | mean of 1 / rank of that passage |
| nDCG@5 | 1 / log2(rank + 1) when the rank is 5 or better, averaged |

The reasoning model runs at temperature 0.1, so answers vary a little between runs. Expect a point or two of difference, not identical numbers.
