# frozen_string_literal: true

require "json"
require "net/http"

module RagOnRails
  # Minimal JSON-over-HTTP client shared by the embedder, reranker and reasoner.
  class Client
    NETWORK_ERRORS = [SystemCallError, SocketError, Timeout::Error, IOError, OpenSSL::SSL::SSLError].freeze

    def initialize(section, settings)
      @section = section
      @settings = settings
    end

    def post(path, payload)
      uri = uri_for(path)
      request = Net::HTTP::Post.new(uri, "Content-Type" => "application/json")
      request.body = JSON.generate(payload)
      JSON.parse(send_request(request, uri))
    rescue JSON::ParserError
      raise ResponseError, "#{@section} server did not return JSON for #{shown(uri)}"
    end

    private

    def uri_for(path) = URI.parse("#{@settings[:base_url].to_s.chomp('/')}#{path}")

    # The address for error messages, without a user:password@ part, since errors end up in logs.
    def shown(uri) = uri.to_s.sub(%r{\A([a-z][a-z0-9+.-]*://)[^/@]*@}i, '\1')

    def send_request(request, uri)
      request["Authorization"] = "Bearer #{@settings[:api_key]}" if @settings[:api_key].present?
      response = Net::HTTP.start(uri.hostname, uri.port, use_ssl: uri.scheme == "https",
                                 open_timeout: 5, read_timeout: @settings[:timeout]) { |http| http.request(request) }
      raise http_error(response, uri) unless response.is_a?(Net::HTTPSuccess)

      response.body.to_s
    rescue *NETWORK_ERRORS => e
      raise ConnectionError, "Could not reach the #{@section} server at #{shown(uri)}: #{network_reason(e, uri)} " \
                             "Then check it with: rails rag:check"
    end

    def network_reason(error, uri)
      case error
      when Errno::ECONNREFUSED
        "nothing is running on port #{uri.port}. Start the server, or fix `#{@section}.base_url` in config/rag_on_rails.yml."
      when Net::OpenTimeout
        "the host did not respond. Check `#{@section}.base_url` in config/rag_on_rails.yml and your firewall."
      when Timeout::Error
        "it did not answer within #{@settings[:timeout]} seconds. It may still be loading the model, so try again, " \
        "use a smaller model, or raise `#{@section}.timeout`."
      when SocketError
        "the host name `#{uri.hostname}` was not found. Fix `#{@section}.base_url` in config/rag_on_rails.yml."
      else
        "#{error.message}. Check that the server is healthy and that `#{@section}.base_url` uses the right http/https."
      end
    end

    def http_error(response, uri)
      detail = response.body.to_s.squish.truncate(300)
      model = @settings[:model]
      if response.code.to_i == 500 && detail.match?(/too large to process|batch size/i)
        return ResponseError.new("The #{@section} server cannot take a question and passage this long. " \
                                 "With llama-server, start it with --ubatch-size 4096 --batch-size 4096. #{detail}")
      end

      case response.code.to_i
      when 401, 403
        ResponseError.new("The #{@section} server refused the request (#{response.code}). Check `#{@section}.api_key`. #{detail}")
      when 404
        hint = if detail.match?(/model/i)
                 "It does not have the model `#{model}`. With Ollama, run: ollama pull #{model}."
               elsif @section == :rerank
                 "It has no rerank endpoint. Use a server that does, such as llama.cpp with --reranking, or set `rerank.enabled: false`."
               else
                 "The address looks wrong. `#{@section}.base_url` usually ends in /v1."
               end
        ResponseError.new("The #{@section} server returned 404 for #{shown(uri)}. #{hint} #{detail}")
      when 503
        ConnectionError.new("The #{@section} server is not ready yet (503), it may still be loading the model. Try again shortly. #{detail}")
      else
        ResponseError.new("The #{@section} server returned #{response.code} for #{shown(uri)}: #{detail}")
      end
    end
  end
end
