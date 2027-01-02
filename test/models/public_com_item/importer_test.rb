# frozen_string_literal: true

require "test_helper"

class PublicComItem::ImporterTest < ActiveSupport::TestCase
  setup do
    @family = families(:dylan_family)
    @item = public_com_items(:one)
    @public_com_account = public_com_accounts(:brokerage)
    @account = @family.accounts.create!(name: "Brokerage", balance: 0, currency: "USD", accountable: Investment.new(subtype: "brokerage"))
    AccountProvider.create!(account: @account, provider: @public_com_account)
    @provider = mock("public_com_provider")
  end

  test "stores the accounts, the portfolio and the history of linked accounts" do
    @provider.expects(:get_accounts).returns([ brokerage_payload, roth_payload ])
    @provider.expects(:get_portfolio).with("5OPU0001").returns(portfolio_payload)
    @provider.expects(:get_history).with("5OPU0001", start_time: Date.new(2026, 1, 1).in_time_zone).returns([ deposit_payload ])

    result = import(sync_start_date: Date.new(2026, 1, 1))

    assert result[:success]
    assert_equal 1, result[:accounts_updated]
    assert_equal 1, result[:accounts_created]
    assert_equal 1, result[:transactions_imported]

    @public_com_account.reload
    assert_equal BigDecimal("1250.75"), @public_com_account.current_balance
    assert_equal BigDecimal("250.75"), @public_com_account.cash_balance
    assert_equal [ "AAPL" ], @public_com_account.raw_holdings_payload.map { |position| position.dig("instrument", "symbol") }
    assert_equal [ "txn_1" ], @public_com_account.raw_activities_payload.pluck("id")
    assert_not_nil @public_com_account.last_holdings_sync

    roth = @item.public_com_accounts.find_by!(account_id: "5OPU0002")
    assert_equal "ROTH_IRA", roth.account_type
    assert_equal "Roth IRA", roth.name
    assert_equal %w[5OPU0001 5OPU0002], @item.reload.raw_payload.pluck("accountId").sort
  end

  test "an empty account stores a zero balance and no positions" do
    @public_com_account.update!(raw_holdings_payload: [ { instrument: { symbol: "AAPL" }, quantity: "1" } ])
    @provider.expects(:get_accounts).returns([ brokerage_payload ])
    @provider.expects(:get_portfolio).returns(accountId: "5OPU0001", accountType: "BROKERAGE", buyingPower: {}, equity: [], positions: [], orders: [])
    @provider.expects(:get_history).returns([])

    result = import

    assert result[:success]
    assert_equal 0, result[:transactions_imported]
    @public_com_account.reload
    assert_equal BigDecimal("0"), @public_com_account.current_balance
    assert_equal BigDecimal("0"), @public_com_account.cash_balance
    assert_empty @public_com_account.raw_holdings_payload
  end

  test "the account value falls back to the equity breakdown" do
    portfolio = portfolio_payload.except(:totalAccountValue)
    @provider.expects(:get_accounts).returns([ brokerage_payload ])
    @provider.expects(:get_portfolio).returns(portfolio)
    @provider.expects(:get_history).returns([])

    import

    assert_equal BigDecimal("1250.75"), @public_com_account.reload.current_balance
  end

  test "unlinked accounts are listed but their data is not fetched" do
    @account.account_providers.destroy_all
    @provider.expects(:get_accounts).returns([ brokerage_payload ])
    @provider.expects(:get_portfolio).never
    @provider.expects(:get_history).never

    assert import[:success]
  end

  test "later imports re-read history from shortly before the last one" do
    last_sync = 2.days.ago.change(usec: 0)
    @public_com_account.update!(last_activities_sync: last_sync, raw_activities_payload: [ deposit_payload.merge(id: "txn_0") ])
    @provider.expects(:get_accounts).returns([ brokerage_payload ])
    @provider.expects(:get_portfolio).returns(portfolio_payload)
    @provider.expects(:get_history).with("5OPU0001", start_time: last_sync - PublicComItem::Importer::HISTORY_OVERLAP).returns([ deposit_payload ])

    result = import

    assert_equal 1, result[:transactions_imported]
    assert_equal %w[txn_0 txn_1], @public_com_account.reload.raw_activities_payload.pluck("id").sort
  end

  test "the first history import reads a year back without a start date" do
    freeze_time do
      @provider.expects(:get_accounts).returns([ brokerage_payload ])
      @provider.expects(:get_portfolio).returns(portfolio_payload)
      @provider.expects(:get_history).with("5OPU0001", start_time: 1.year.ago).returns([])

      assert import[:success]
    end
  end

  test "a key without history access still imports balances and logs a warning" do
    @provider.expects(:get_accounts).returns([ brokerage_payload ])
    @provider.expects(:get_portfolio).returns(portfolio_payload)
    @provider.expects(:get_history).raises(api_error(:access_forbidden, 403))

    result = nil
    assert_difference -> { DebugLogEntry.where(provider_key: "public_com").count }, 1 do
      result = import
    end

    assert result[:success]
    assert_equal BigDecimal("1250.75"), @public_com_account.reload.current_balance
    entry = DebugLogEntry.where(provider_key: "public_com").recent.first
    assert_equal "warn", entry.level
    assert_equal @family, entry.family
    assert_equal @public_com_account.account_provider, entry.account_provider
    assert_equal 403, entry.metadata["http_status"]
  end

  test "a rejected key marks the connection for update and fails the import" do
    @provider.expects(:get_accounts).raises(api_error(:unauthorized, 401))

    assert_raises(Provider::PublicCom::PublicComError) { import }
    assert @item.reload.requires_update?
  end

  test "a key rejected while fetching a portfolio marks the connection for update" do
    @provider.expects(:get_accounts).returns([ brokerage_payload ])
    @provider.expects(:get_portfolio).raises(api_error(:unauthorized, 401))

    assert_raises(Provider::PublicCom::PublicComError) { import }
    assert @item.reload.requires_update?
  end

  test "an outage listing accounts is logged and reported as a failed import" do
    @provider.expects(:get_accounts).raises(api_error(:unavailable, 503))

    result = nil
    assert_difference -> { DebugLogEntry.where(provider_key: "public_com", level: "error").count }, 1 do
      result = import
    end

    assert_not result[:success]
    assert @item.reload.good?
  end

  test "a failed portfolio fetch counts as a failure and leaves the stored data" do
    @public_com_account.update!(current_balance: 99)
    @provider.expects(:get_accounts).returns([ brokerage_payload ])
    @provider.expects(:get_portfolio).raises(api_error(:unavailable, 503))
    @provider.expects(:get_history).never

    result = import

    assert_not result[:success]
    assert_equal 1, result[:transactions_failed]
    assert_equal BigDecimal("99"), @public_com_account.reload.current_balance
  end

  test "a successful import clears an earlier requires_update status" do
    @item.update!(status: :requires_update)
    @provider.expects(:get_accounts).returns([ brokerage_payload ])
    @provider.expects(:get_portfolio).returns(portfolio_payload)
    @provider.expects(:get_history).returns([])

    assert import[:success]
    assert @item.reload.good?
  end

  private

    def import(sync_start_date: nil)
      PublicComItem::Importer.new(@item, public_com_provider: @provider, sync_start_date: sync_start_date).import
    end

    def api_error(error_type, status)
      Provider::PublicCom::PublicComError.new("Public API error", error_type, http_status: status)
    end

    def brokerage_payload
      { accountId: "5OPU0001", accountType: "BROKERAGE", optionsLevel: "NONE", brokerageAccountType: "CASH", tradePermissions: "BUY_AND_SELL" }
    end

    def roth_payload
      { accountId: "5OPU0002", accountType: "ROTH_IRA", optionsLevel: "NONE", brokerageAccountType: "CASH", tradePermissions: "BUY_AND_SELL" }
    end

    def portfolio_payload
      {
        accountId: "5OPU0001",
        accountType: "BROKERAGE",
        buyingPower: { cashOnlyBuyingPower: "250.75", buyingPower: "250.75", optionsBuyingPower: "0" },
        totalAccountValue: "1250.75",
        cash: "250.75",
        equity: [ { type: "CASH", value: "250.75", percentageOfPortfolio: "20.05" }, { type: "STOCK", value: "1000.00", percentageOfPortfolio: "79.95" } ],
        positions: [
          {
            instrument: { symbol: "AAPL", name: "Apple Inc.", type: "EQUITY" },
            quantity: "5",
            currentValue: "1000.00",
            costBasis: { totalCost: "900.00", unitCost: "180.00" }
          }
        ],
        orders: []
      }
    end

    def deposit_payload
      {
        id: "txn_1",
        timestamp: "2026-01-05T15:00:00Z",
        type: "MONEY_MOVEMENT",
        subType: "DEPOSIT",
        accountNumber: "5OPU0001",
        description: "ACH deposit",
        netAmount: "500.00",
        principalAmount: "500.00",
        direction: "INCOMING"
      }
    end
end
