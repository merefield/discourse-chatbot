# frozen_string_literal: true

module DiscourseChatbot
  # One deadline covers negotiation, streamed data and any permitted reconnect.
  class BoundedHttp
    class Error < StandardError
      attr_reader :code, :retry_after

      def initialize(code, retry_after: nil)
        @code = code.to_s
        @retry_after = retry_after
        super(@code)
      end
    end

    class Guard < Faraday::Middleware
      def initialize(app, limits)
        super(app)
        @limits = limits
      end

      def call(env)
        @limits.perform(env) { @app.call(env) }
      end
    end

    def self.valid_endpoint?(url)
      uri = URI.parse(url)
      uri.is_a?(URI::HTTPS) && uri.host.present? && !uri.userinfo && !uri.fragment && !uri.query &&
        uri.port == 443 && FinalDestination.new(url).validate_uri
    rescue URI::InvalidURIError, ArgumentError
      false
    end

    attr_reader :bytes, :requests, :last_method, :status

    def initialize(endpoint, headers = {})
      raise Error, :invalid_endpoint unless self.class.valid_endpoint?(endpoint)
      @endpoint = endpoint
      @headers = headers
      @bytes = @requests = 0
    end

    def inspect
      "#<#{self.class.name} requests=#{requests} bytes=#{bytes}>"
    end

    def install(connection)
      connection.proxy = nil
      connection.use Guard, self
      connection.adapter FinalDestination::FaradayAdapter
    end

    def limit(seconds:, body_bytes:, total_bytes: body_bytes, requests: 1)
      @deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
      @body_bytes = body_bytes
      @max_bytes = @bytes + total_bytes
      @max_requests = @requests + requests
      # Older FinalDestination adapters only set timeouts on individual reads.
      Timeout.timeout(remaining) { yield }
    rescue Timeout::Error, Faraday::TimeoutError
      raise Error.new(:timeout), cause: nil
    rescue Faraday::Error, SocketError, IOError, SystemCallError, OpenSSL::SSL::SSLError
      raise Error.new(:unavailable), cause: nil
    end

    def post_json(payload, seconds:, body_bytes:)
      body = +""
      limit(seconds: seconds, body_bytes: body_bytes) do
        Faraday
          .new(url: @endpoint) { |connection| install(connection) }
          .post("") do |request|
            request.headers["Content-Type"] = "application/json"
            request.body = payload
            request.options.on_data = proc { |chunk, *_| body << chunk }
          end
      end
      JSON.parse(body, max_nesting: 32)
    rescue JSON::ParserError
      raise Error.new(:invalid_response), cause: nil
    end

    def perform(env)
      @last_method = env.request_headers["Mcp-Method"]
      raise Error, :request_limit if (@requests += 1) > @max_requests
      unless %i[post delete].include?(env.method) && env.url == URI(@endpoint) &&
               self.class.valid_endpoint?(env.url.to_s)
        raise Error, :invalid_endpoint
      end
      env.request.timeout = remaining
      env.request.open_timeout = [remaining, 5].min
      env.request_headers.update(@headers)
      env.request_headers["Accept-Encoding"] = "identity"
      callback = env.request.on_data
      received = 0
      env.request.on_data =
        proc do |chunk, size, response|
          remaining
          received += chunk.bytesize
          @bytes += chunk.bytesize
          raise Error, :too_large if received > @body_bytes || @bytes > @max_bytes
          check_status(response) if response&.status
          callback.call(chunk, size, response)
        end
      yield.on_complete { |response| check_status(response) }
    rescue Faraday::TimeoutError, Timeout::Error
      # The SDK treats a Faraday error on server/discover as evidence of a classic server.
      raise Error.new(:timeout), cause: nil
    rescue Faraday::ConnectionFailed,
           Faraday::SSLError,
           SocketError,
           IOError,
           SystemCallError,
           OpenSSL::SSL::SSLError => error
      code = error.cause.is_a?(Timeout::Error) ? :timeout : :unavailable
      raise Error.new(code), cause: nil
    rescue Net::ProtocolError => error
      code = error.class.name == "FinalDestination::ResponseTooLarge" ? :too_large : :protocol
      raise Error.new(code), cause: nil
    ensure
      @headers.each_key { |header| env.request_headers.delete(header) }
    end

    private

    def remaining
      seconds = @deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
      raise Error, :timeout unless seconds.positive?
      seconds
    end

    def check_status(env)
      @status = env.status
      case env.status
      when 200..299
        nil
      when 401, 403
        raise Error, :unauthorized
      when 429, 503
        delay = env.response_headers["Retry-After"].to_s
        seconds =
          if delay.match?(/\A\d+\z/)
            delay.to_i
          elsif delay.present?
            begin
              (Time.httpdate(delay) - Time.now).ceil
            rescue StandardError
              60
            end
          else
            60
          end
        raise Error.new(
                env.status == 429 ? :rate_limited : :unavailable,
                retry_after: seconds.clamp(1, 86_400),
              )
      when 400, 404, 405, 406, 415, 422
        # The lifecycle probe can be rejected by a classic server.
        return if env.request_headers["Mcp-Method"] == "server/discover"
        raise Error, :session_expired if env.status == 404 && env.request_headers["Mcp-Session-Id"]
        raise Error, :protocol
      when 300..399
        raise Error, :redirect
      else
        raise Error, :unavailable
      end
    end
  end
end
