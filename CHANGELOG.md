# Changelog

## 0.1.0 (2026-12-28)

- First version
- Setup checks and error messages that say how to fix the problem
- Step-by-step install guide in the README: Ruby, PostgreSQL and pgvector, Ollama, a llama.cpp reranker, and the common `rails rag:check` failures
- The generated `config/rag_on_rails.yml` sets `rerank.activation: sigmoid`, because llama.cpp returns raw scores outside 0..1
- Tests for the install generator and for `rails rag:check` rerank failures (server started without `--reranking`, raw scores, a model that is not a reranker)
