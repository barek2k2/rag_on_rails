# frozen_string_literal: true

require "json"
require "webrick"

# Stands in for Ollama and a rerank server over real HTTP. "Meaning" is a small
# table of concepts, so synonyms get similar vectors without sharing any words.
class FakeModelServer
  CONCEPTS = [
    %w[return returns refund refunds sent money], %w[sale sales discounted discount], %w[ship shipping delivery deliver arrive],
    %w[card payment pay expired], %w[password login account], %w[summer june season], %w[warranty repair broken], %w[france paris]
  ].freeze
  DIMENSIONS = CONCEPTS.size + 1

  attr_reader :requests
  attr_accessor :chat_reply, :raw_scores

  def initialize
    @requests = []
    @server = WEBrick::HTTPServer.new(Port: 0, BindAddress: "127.0.0.1", Logger: WEBrick::Log.new(File::NULL), AccessLog: [])
    mount("/v1/embeddings") { |body| { data: body["input"].each_with_index.map { |text, i| { index: i, embedding: vector(text) } }.reverse } }
    mount("/v1/rerank") { |body| { results: body["documents"].each_with_index.map { |doc, i| { index: i, relevance_score: relevance(body["query"], doc) } }.reverse } }
    mount("/tei/rerank") { |body| body["texts"].each_with_index.map { |doc, i| { index: i, score: relevance(body["query"], doc) } } }
    # A model that is not a reranker: every passage gets the same score.
    mount("/flat/rerank") { |body| { results: body["documents"].each_index.map { |i| { index: i, relevance_score: 0.5 } } } }
    mount("/v1/chat/completions") { |_| { choices: [{ message: { content: chat_reply } }] } }
    @server.mount_proc("/broken/embeddings") { |_, response| response.status = 500; response.body = "model not loaded" }
    @server.mount_proc("/slow/embeddings") { |_, _| sleep 1 }
    { "/loading" => [503, "Loading model"], "/nomodel" => [404, 'model "nomic" not found, try pulling it first'],
      "/nowhere" => [404, "page not found"], "/denied" => [401, "bad key"],
      # llama-server with the default batch size, given a long question and passage
      "/toolong" => [500, '{"error":{"code":500,"message":"input (577 tokens) is too large to process. increase the physical batch size (current batch size: 512)"}}'],
      # llama-server started without --reranking
      "/norerank" => [501, '{"error":{"code":501,"message":"This server does not support reranking. Start it with `--reranking`","type":"not_supported_error"}}'] }.each do |path, (status, text)|
      @server.mount_proc(path) { |_, response| response.status = status; response.body = text }
    end
    @thread = Thread.new { @server.start }
    reset
  end

  def url = "http://127.0.0.1:#{@server.config[:Port]}/v1"
  # Without this the process can hang on exit while WEBrick threads are alive.
  def stop
    @server.shutdown
    @thread.join(5)
  end

  def reset = (@requests.clear; @chat_reply = "Yes [1]."; @raw_scores = false)
  def calls(path) = @requests.select { |request| request[:path].end_with?(path) }.map { |request| request[:body] }

  def vector(text)
    words = text.downcase.scan(/[a-z0-9]+/)
    CONCEPTS.map { |concept| words.count { |word| concept.include?(word) }.to_f } + [0.1]
  end

  # Fraction of the question's concepts the passage covers.
  def relevance(query, doc)
    wanted = vector(query).first(CONCEPTS.size).each_index.select { |i| vector(query)[i].positive? }
    score = wanted.empty? ? 0.0 : wanted.count { |i| vector(doc)[i].positive? }.fdiv(wanted.size)
    score = 0.9 if query.downcase.scan(/\b\d{4}\b/).any? { |code| doc.include?(code) }
    raw_scores ? (score * 10) - 5 : score
  end

  private

  def mount(path)
    @server.mount_proc(path) do |request, response|
      body = JSON.parse(request.body)
      @requests << { path: path, body: body }
      response["Content-Type"] = "application/json"
      response.body = JSON.generate(yield(body))
    end
  end
end
