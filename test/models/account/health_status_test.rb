require "test_helper"

class Account::HealthStatusTest < ActiveSupport::TestCase
  setup do
    @account = accounts(:investment)
  end

  test "a healthy account has no issues" do
    @account.syncs.create!(status: :completed, completed_at: 1.hour.ago)

    assert_empty Account::HealthStatus.new(@account).issues
  end

  test "a failed last sync is an error" do
    @account.syncs.create!(status: :failed, failed_at: 1.hour.ago, error: "Provider timeout")

    issue = Account::HealthStatus.new(@account).issues.sole

    assert_equal :error, issue.severity
    assert_equal I18n.t("accounts.health_status.sync_failed.message"), issue.message
    assert_nil issue.link
  end

  test "a stale last sync is a warning" do
    @account.syncs.create!(status: :stale, created_at: 2.days.ago)

    issue = Account::HealthStatus.new(@account).issues.sole

    assert_equal I18n.t("accounts.health_status.sync_stale.message"), issue.message
    assert_equal :warning, issue.severity
  end

  # Sync.clean marks it stale only after a day; the header stops showing it as
  # syncing after Sync::VISIBLE_FOR.
  test "a retry whose job was lost after a failure is a stale warning" do
    @account.syncs.create!(status: :failed, failed_at: 2.hours.ago, created_at: 2.hours.ago)
    @account.syncs.create!(status: :pending, created_at: Sync::VISIBLE_FOR.ago - 1.minute)

    issue = Account::HealthStatus.new(@account).issues.sole

    assert_equal I18n.t("accounts.health_status.sync_stale.message"), issue.message
    assert_equal :warning, issue.severity
  end

  test "a sync still running shows no issue" do
    @account.syncs.create!(status: :failed, failed_at: 2.hours.ago, created_at: 2.hours.ago)
    @account.syncs.create!(status: :syncing, created_at: 1.minute.ago)

    assert_empty Account::HealthStatus.new(@account).issues
  end

  test "a sync that went through after a failed one clears the issue" do
    @account.syncs.create!(status: :failed, failed_at: 2.hours.ago, created_at: 2.hours.ago)
    @account.syncs.create!(status: :completed, completed_at: 1.hour.ago, created_at: 1.hour.ago)

    assert_empty Account::HealthStatus.new(@account).issues
  end

  test "positions below zero list each security and link to the holdings tab" do
    @account.entries.create!(
      name: "Sell 3 shares of MSFT", date: 3.days.ago.to_date, amount: -1200, currency: "USD",
      entryable: Trade.new(security: securities(:msft), qty: -3, price: 400, currency: "USD", investment_activity_label: "Sell")
    )
    Holding::Materializer.new(@account, strategy: :forward).materialize_holdings

    issue = Account::HealthStatus.new(@account).issues.sole

    assert_equal :warning, issue.severity
    assert_equal I18n.t("accounts.health_status.negative_positions.message"), issue.message
    assert_equal [ Account::NegativePosition.new(securities(:msft), 3.days.ago.to_date, -3) ], issue.details
    assert_equal I18n.t("accounts.health_status.negative_positions.hint"), issue.hint
    assert_equal Rails.application.routes.url_helpers.account_path(@account, tab: "holdings"), issue.link[:href]
  end

  test "an institution SimpleFIN Bridge can no longer sign in to is a warning linking to the bridge" do
    simplefin_account = simplefin_account_for_reauth(conn_id: "MX-MBR-1")
    AccountProvider.create!(account: @account, provider: simplefin_account)

    issue = Account::HealthStatus.new(@account).issues.sole

    assert_equal :warning, issue.severity
    assert_equal I18n.t("accounts.health_status.simplefin_reauth.message", institution: "First Bank"), issue.message
    assert_equal SimplefinItem::BRIDGE_URL, issue.link[:href]
  end

  test "a legacy SimpleFIN link reports the institution's sign-in too" do
    @account.update!(simplefin_account: simplefin_account_for_reauth(conn_id: "MX-MBR-1"))

    assert_equal I18n.t("accounts.health_status.simplefin_reauth.message", institution: "First Bank"),
      Account::HealthStatus.new(@account).issues.sole.message
  end

  test "another institution's sign-in on the same SimpleFIN connection is not this account's issue" do
    AccountProvider.create!(account: @account, provider: simplefin_account_for_reauth(conn_id: "MX-MBR-2"))

    assert_empty Account::HealthStatus.new(@account).issues
  end

  private
    def simplefin_account_for_reauth(conn_id:)
      item = SimplefinItem.create!(family: @account.family, name: "SimpleFIN", access_url: "https://example.com/access")
      item.upsert_simplefin_snapshot!(
        "errlist" => [ { "code" => "con.auth", "msg" => "Auth required", "conn_id" => "MBR-1" } ],
        "connections" => [
          { "conn_id" => "MX-MBR-1", "name" => "First Bank" },
          { "conn_id" => "MX-MBR-2", "name" => "Second Bank" }
        ],
        "accounts" => []
      )
      item.simplefin_accounts.create!(
        name: "Brokerage", account_id: "sf-brokerage", currency: "USD", account_type: "investment",
        current_balance: 10000, raw_payload: { "id" => "sf-brokerage", "conn_id" => conn_id }
      )
    end
end
