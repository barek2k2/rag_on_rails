# frozen_string_literal: true

require "test_helper"

class HealthCheckTest < TestCase
  def test_reports_each_part
    Policy.create!(body: "refund")
    checks = RagOnRails::HealthCheck.new.call
    assert_equal %w[config database embedding rerank reasoning jobs files Policy Note Manual], checks.map(&:name)
    assert checks.all?(&:ok), checks.reject(&:ok).map(&:message).join

    use_config(rerank: { base_url: "http://127.0.0.1:1/v1" })
    RagOnRails::Chunk.delete_all
    failed = RagOnRails::HealthCheck.new.call.reject(&:ok)
    assert_equal %w[rerank Policy], failed.map(&:name)
    assert_match "rag:index[Policy]", failed.last.message
  end

  def test_skips_rerank_when_disabled
    use_config(rerank: { enabled: false, base_url: "http://127.0.0.1:1/v1" })
    names = RagOnRails::HealthCheck.new.call.map(&:name)
    refute_includes names, "rerank"
    assert_includes names, "reasoning"
  end

  def test_rerank_server_started_without_reranking
    use_config(rerank: { base_url: SERVER.url.sub("/v1", "/norerank") })
    check = rerank_check
    refute check.ok
    assert_match "returned 501", check.message
    assert_match "Start it with `--reranking`", check.message
  end

  def test_raw_rerank_scores_need_sigmoid
    SERVER.raw_scores = true
    check = rerank_check
    refute check.ok
    assert_match "raw scores outside 0..1", check.message
    assert_match "rerank.activation: sigmoid", check.message

    use_config(rerank: { activation: "sigmoid" })
    check = rerank_check
    assert check.ok, check.message
    good, bad = check.message.scan(/\d+\.\d+/).map(&:to_f)
    assert_operator good, :>, 0.9
    assert_operator bad, :<, 0.1
  end

  def test_model_that_is_not_a_reranker
    use_config(rerank: { base_url: SERVER.url.sub("/v1", "/flat") })
    check = rerank_check
    refute check.ok
    assert_match "did not score a relevant passage", check.message
    assert_match "Is `bge-reranker-v2-m3` a reranker model?", check.message
  end

  private

  def rerank_check = RagOnRails::HealthCheck.new.call.find { |check| check.name == "rerank" }
end
