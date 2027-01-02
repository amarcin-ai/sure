# frozen_string_literal: true

# Read-only client for Public's Trading API. A personal secret key is exchanged
# for a short-lived access token, which authorises the account, portfolio and
# history reads below. Public's keys can also place orders, so this client only
# ever issues the token exchange and GET requests; it has no trading methods.
class Provider::PublicCom
  include HTTParty
  include SameOriginRedirects
  extend SslConfigurable

  BASE_URL = "https://api.public.com"
  ACCESS_TOKEN_PATH = "/userapiauthservice/personal/access-tokens"
  ACCESS_TOKEN_VALIDITY_MINUTES = 15
  # A cached token is replaced this long before it expires, so a sync never
  # starts a request with a token about to lapse.
  ACCESS_TOKEN_REFRESH_MARGIN = 1.minute
  HISTORY_PAGE_SIZE = 100
  # History syncs are date-window bounded; this is only a runaway cursor guard.
  MAX_HISTORY_PAGES = 100
  MAX_RETRIES = 3
  MAX_RETRY_DELAY = 30

  RETRYABLE_ERRORS = [
    SocketError,
    Net::OpenTimeout,
    Net::ReadTimeout,
    Errno::ECONNRESET,
    Errno::ECONNREFUSED,
    Errno::ETIMEDOUT,
    EOFError
  ].freeze

  headers "User-Agent" => "Sure Finance Public Client"
  default_options.merge!({ timeout: 60 }.merge(httparty_ssl_options))

  class PublicComError < StandardError
    attr_reader :error_type, :http_status

    def initialize(message, error_type = :unknown, http_status: nil)
      super(message)
      @error_type = error_type
      @http_status = http_status
    end
  end

  class RetryableResponse < StandardError; end
  private_constant :RetryableResponse

  # Where access tokens are cached between requests and syncs: an object
  # answering #cached_access_token (a token still valid, or nil) and
  # #store_access_token!(token, expires_at). Without one, tokens live as long as
  # this client.
  class MemoryTokenStore
    def cached_access_token
      @access_token if @access_token && @expires_at > Time.current + ACCESS_TOKEN_REFRESH_MARGIN
    end

    def store_access_token!(access_token, expires_at)
      @access_token = access_token
      @expires_at = expires_at
    end
  end

  def initialize(secret_key:, token_store: MemoryTokenStore.new)
    @secret_key = secret_key.to_s.strip
    raise PublicComError.new("Public secret key is required", :not_configured) if @secret_key.blank?

    @token_store = token_store
  end

  # The brokerage accounts the key can see.
  def get_accounts
    payload = authorized_get("/userapigateway/trading/account", operation: "get_accounts")
    Array(payload[:accounts])
  end

  # Positions, cash and total value of one account.
  def get_portfolio(account_id)
    authorized_get("/userapigateway/trading/#{encode(account_id)}/portfolio/v2", operation: "get_portfolio")
  end

  # Every transaction on the account between start_time and end_time, across
  # all pages.
  def get_history(account_id, start_time:, end_time: Time.current)
    path = "/userapigateway/trading/#{encode(account_id)}/history"
    query = { start: iso8601(start_time), end: iso8601(end_time), pageSize: HISTORY_PAGE_SIZE }
    transactions = []
    seen_tokens = Set.new

    MAX_HISTORY_PAGES.times do
      page = authorized_get(path, query: query, operation: "get_history")
      transactions.concat(Array(page[:transactions]))

      next_token = page[:nextToken].presence
      return transactions if next_token.nil?
      raise PublicComError.new("Public history pagination returned a repeated page token", :pagination_error) unless seen_tokens.add?(next_token)

      query = query.merge(nextToken: next_token)
    end

    raise PublicComError.new("Public history pagination exceeded #{MAX_HISTORY_PAGES} pages", :pagination_error)
  end

  private

    attr_reader :secret_key, :token_store

    def authorized_get(path, operation:, query: nil)
      fetch = -> do
        response = with_retries(operation) do
          self.class.get("#{BASE_URL}#{path}", query: query, headers: auth_headers(access_token))
        end
        handle_response(response, operation: operation)
      end

      begin
        fetch.call
      rescue PublicComError => e
        # A cached token can be revoked before it expires; one fresh exchange
        # tells that apart from a secret key Public no longer accepts.
        raise unless e.error_type == :unauthorized && @access_token_from_cache

        @access_token = request_access_token
        @access_token_from_cache = false
        fetch.call
      end
    end

    def access_token
      @access_token ||= begin
        cached = token_store.cached_access_token.presence
        @access_token_from_cache = cached.present?
        cached || request_access_token
      end
    end

    def request_access_token
      expires_at = Time.current + ACCESS_TOKEN_VALIDITY_MINUTES.minutes
      response = with_retries("create_access_token") do
        self.class.post(
          "#{BASE_URL}#{ACCESS_TOKEN_PATH}",
          body: { secret: secret_key, validityInMinutes: ACCESS_TOKEN_VALIDITY_MINUTES }.to_json,
          headers: { "Content-Type" => "application/json", "Accept" => "application/json" }
        )
      end

      # Public answers a secret key it does not accept with 400, 401 or 403.
      if response.code.in?([ 400, 401, 403 ])
        raise PublicComError.new("Public rejected the secret key", :unauthorized, http_status: response.code)
      end

      token = handle_response(response, operation: "create_access_token")[:accessToken].to_s
      raise PublicComError.new("Public returned no access token", :invalid_response, http_status: response.code) if token.blank?

      token_store.store_access_token!(token, expires_at)
      token
    end

    def auth_headers(token)
      {
        "Authorization" => "Bearer #{token}",
        "Accept" => "application/json"
      }
    end

    # Retries network failures, rate limits and server errors with exponential
    # backoff, waiting at least as long as Public's Retry-After asks.
    def with_retries(operation)
      attempt = 0

      begin
        attempt += 1
        response = yield

        if retryable_status?(response.code) && attempt <= MAX_RETRIES
          sleep(retry_delay(attempt, response))
          raise RetryableResponse
        end

        response
      rescue RetryableResponse
        retry
      rescue *RETRYABLE_ERRORS => e
        if attempt <= MAX_RETRIES
          sleep(retry_delay(attempt))
          retry
        end

        raise PublicComError.new("Public #{operation} failed after #{MAX_RETRIES} retries: #{e.class}", :request_failed)
      end
    end

    def retryable_status?(code)
      code == 429 || code.between?(500, 599)
    end

    def retry_delay(attempt, response = nil)
      backoff = 2**attempt
      retry_after = response&.headers&.[]("retry-after").to_s
      requested = retry_after.match?(/\A\d+\z/) ? retry_after.to_i : 0

      [ [ backoff, requested ].max, MAX_RETRY_DELAY ].min
    end

    # Error messages name the operation and status only: Public's error bodies
    # are not needed to diagnose a failure and could echo request details.
    def handle_response(response, operation:)
      case response.code
      when 200
        parse_json(response.body, operation: operation)
      when 401
        raise PublicComError.new("Public rejected the access token (#{operation})", :unauthorized, http_status: 401)
      when 403
        raise PublicComError.new("Public denied access (#{operation})", :access_forbidden, http_status: 403)
      when 404
        raise PublicComError.new("Public resource not found (#{operation})", :not_found, http_status: 404)
      when 429
        raise PublicComError.new("Public rate limit exceeded (#{operation})", :rate_limited, http_status: 429)
      when 500..599
        raise PublicComError.new("Public is unavailable (#{operation}): HTTP #{response.code}", :unavailable, http_status: response.code)
      else
        raise PublicComError.new("Public request failed (#{operation}): HTTP #{response.code}", :request_failed, http_status: response.code)
      end
    end

    def parse_json(body, operation:)
      parsed = JSON.parse(body.to_s)
      raise PublicComError.new("Invalid response from Public (#{operation})", :invalid_response) unless parsed.is_a?(Hash)

      parsed.with_indifferent_access
    rescue JSON::ParserError
      raise PublicComError.new("Invalid response from Public (#{operation})", :invalid_response)
    end

    def encode(value)
      ERB::Util.url_encode(value.to_s)
    end

    def iso8601(time)
      time.to_time.utc.iso8601
    end
end
