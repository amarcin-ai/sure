# frozen_string_literal: true

require "test_helper"

class Provider::PublicComTest < ActiveSupport::TestCase
  TOKEN_URL = "https://api.public.com/userapiauthservice/personal/access-tokens"
  ACCOUNTS_URL = "https://api.public.com/userapigateway/trading/account"
  PORTFOLIO_URL = "https://api.public.com/userapigateway/trading/ACC1/portfolio/v2"
  HISTORY_URL = %r{\Ahttps://api\.public\.com/userapigateway/trading/ACC1/history}

  setup do
    @store = Provider::PublicCom::MemoryTokenStore.new
    @provider = Provider::PublicCom.new(secret_key: " test_secret \n", token_store: @store)
    @provider.stubs(:sleep)
  end

  test "requires a secret key" do
    error = assert_raises(Provider::PublicCom::PublicComError) { Provider::PublicCom.new(secret_key: "  ") }
    assert_equal :not_configured, error.error_type
  end

  test "exchanges the stripped secret key for an access token and sends it as a bearer token" do
    token_request = stub_token_request("access-1")
    accounts_request = stub_request(:get, ACCOUNTS_URL)
      .with(headers: { "Authorization" => "Bearer access-1" })
      .to_return(json_response({ accounts: [ { accountId: "ACC1", accountType: "BROKERAGE" } ] }))

    accounts = @provider.get_accounts

    assert_equal [ "ACC1" ], accounts.map { |account| account[:accountId] }
    assert_requested token_request, times: 1
    assert_requested accounts_request, times: 1
    assert_requested(:post, TOKEN_URL) { |request| JSON.parse(request.body) == { "secret" => "test_secret", "validityInMinutes" => 15 } }
  end

  test "reuses a cached access token across clients until shortly before it expires" do
    stub_token_request("access-1")
    stub_request(:get, ACCOUNTS_URL).to_return(json_response({ accounts: [] }))

    @provider.get_accounts
    Provider::PublicCom.new(secret_key: "test_secret", token_store: @store).tap { |client| client.stubs(:sleep) }.get_accounts
    assert_requested :post, TOKEN_URL, times: 1

    travel 14.minutes + 1.second do
      Provider::PublicCom.new(secret_key: "test_secret", token_store: @store).tap { |client| client.stubs(:sleep) }.get_accounts
    end
    assert_requested :post, TOKEN_URL, times: 2
  end

  test "replaces a cached token Public no longer accepts with one fresh exchange" do
    @store.store_access_token!("revoked", 10.minutes.from_now)
    stub_token_request("fresh")
    stub_request(:get, ACCOUNTS_URL).with(headers: { "Authorization" => "Bearer revoked" }).to_return(status: 401)
    stub_request(:get, ACCOUNTS_URL).with(headers: { "Authorization" => "Bearer fresh" }).to_return(json_response({ accounts: [] }))

    assert_equal [], @provider.get_accounts
    assert_equal "fresh", @store.cached_access_token
  end

  test "a 401 with a freshly issued token is a credentials error" do
    stub_token_request("fresh")
    stub_request(:get, ACCOUNTS_URL).to_return(status: 401)

    error = assert_raises(Provider::PublicCom::PublicComError) { @provider.get_accounts }
    assert_equal :unauthorized, error.error_type
    assert_requested :post, TOKEN_URL, times: 1
  end

  test "a rejected secret key is a credentials error that does not echo the key" do
    stub_request(:post, TOKEN_URL).to_return(status: 400, body: { message: "bad secret test_secret" }.to_json)

    error = assert_raises(Provider::PublicCom::PublicComError) { @provider.get_accounts }
    assert_equal :unauthorized, error.error_type
    assert_equal 400, error.http_status
    assert_not_includes error.message, "test_secret"
  end

  test "a token response without a token is an invalid response" do
    stub_request(:post, TOKEN_URL).to_return(json_response({}))

    error = assert_raises(Provider::PublicCom::PublicComError) { @provider.get_accounts }
    assert_equal :invalid_response, error.error_type
  end

  test "retries rate limits and server errors, honouring Retry-After up to the cap" do
    stub_token_request("access-1")
    stub_request(:get, PORTFOLIO_URL)
      .to_return({ status: 429, headers: { "Retry-After" => "5" } }, { status: 503 }, json_response({ cash: "10.00", positions: [] }))
    @provider.expects(:sleep).with(5).once
    @provider.expects(:sleep).with(4).once

    assert_equal "10.00", @provider.get_portfolio("ACC1")[:cash]
  end

  test "gives up after the retry limit with the status as the error type" do
    stub_token_request("access-1")
    stub_request(:get, PORTFOLIO_URL).to_return(status: 500, body: "token=access-1")

    error = assert_raises(Provider::PublicCom::PublicComError) { @provider.get_portfolio("ACC1") }
    assert_equal :unavailable, error.error_type
    assert_requested :get, PORTFOLIO_URL, times: Provider::PublicCom::MAX_RETRIES + 1
    assert_not_includes error.message, "access-1"
  end

  test "retries network failures and wraps the last one" do
    stub_token_request("access-1")
    stub_request(:get, PORTFOLIO_URL).to_raise(Net::ReadTimeout)

    error = assert_raises(Provider::PublicCom::PublicComError) { @provider.get_portfolio("ACC1") }
    assert_equal :request_failed, error.error_type
    assert_requested :get, PORTFOLIO_URL, times: Provider::PublicCom::MAX_RETRIES + 1
  end

  test "maps a forbidden history read to access_forbidden" do
    stub_token_request("access-1")
    stub_request(:get, HISTORY_URL).to_return(status: 403)

    error = assert_raises(Provider::PublicCom::PublicComError) { @provider.get_history("ACC1", start_time: 1.day.ago) }
    assert_equal :access_forbidden, error.error_type
  end

  test "reads every history page in the window" do
    stub_token_request("access-1")
    start_time = Time.utc(2026, 1, 1)
    end_time = Time.utc(2026, 2, 1)
    stub_request(:get, HISTORY_URL)
      .with(query: { start: "2026-01-01T00:00:00Z", end: "2026-02-01T00:00:00Z", pageSize: "100" })
      .to_return(json_response({ transactions: [ { id: "t1" } ], nextToken: "page-2" }))
    stub_request(:get, HISTORY_URL)
      .with(query: { start: "2026-01-01T00:00:00Z", end: "2026-02-01T00:00:00Z", pageSize: "100", nextToken: "page-2" })
      .to_return(json_response({ transactions: [ { id: "t2" } ], nextToken: nil }))

    transactions = @provider.get_history("ACC1", start_time: start_time, end_time: end_time)

    assert_equal %w[t1 t2], transactions.map { |transaction| transaction[:id] }
  end

  test "stops on a repeated history page token" do
    stub_token_request("access-1")
    stub_request(:get, HISTORY_URL).to_return(json_response({ transactions: [], nextToken: "same" }))

    error = assert_raises(Provider::PublicCom::PublicComError) { @provider.get_history("ACC1", start_time: 1.day.ago) }
    assert_equal :pagination_error, error.error_type
  end

  test "does not follow redirects with the access token" do
    stub_token_request("access-1")
    stub_request(:get, ACCOUNTS_URL).to_return(status: 302, headers: { "Location" => "https://evil.example/collect" })

    error = assert_raises(Provider::PublicCom::PublicComError) { @provider.get_accounts }
    assert_equal :request_failed, error.error_type
    assert_not_requested :get, "https://evil.example/collect"
  end

  test "rejects a response that is not a JSON object" do
    stub_token_request("access-1")
    stub_request(:get, ACCOUNTS_URL).to_return(status: 200, body: "[]")

    error = assert_raises(Provider::PublicCom::PublicComError) { @provider.get_accounts }
    assert_equal :invalid_response, error.error_type
  end

  test "encodes the account id into the path" do
    stub_token_request("access-1")
    request = stub_request(:get, "https://api.public.com/userapigateway/trading/A%2FB/portfolio/v2").to_return(json_response({}))

    @provider.get_portfolio("A/B")

    assert_requested request
  end

  test "has no methods beyond reading accounts, portfolios and history" do
    assert_equal %i[get_accounts get_history get_portfolio], Provider::PublicCom.public_instance_methods(false).sort
  end

  private

    def stub_token_request(token)
      stub_request(:post, TOKEN_URL).to_return(json_response({ accessToken: token }))
    end

    def json_response(body)
      { status: 200, body: body.to_json, headers: { "Content-Type" => "application/json" } }
    end
end
