# frozen_string_literal: true

require "test_helper"

class PublicComAccount::ActivitiesProcessorTest < ActiveSupport::TestCase
  setup do
    @family = families(:dylan_family)
    @public_com_account = public_com_accounts(:brokerage)
    @account = @family.accounts.create!(name: "Brokerage", balance: 0, cash_balance: 0, currency: "USD", accountable: Investment.new(subtype: "brokerage"))
    AccountProvider.create!(account: @account, provider: @public_com_account)
    @public_com_account.reload
  end

  test "imports a buy as a trade with its fee" do
    store(trade("buy_1", side: "BUY", quantity: "2", principalAmount: "-300.00", netAmount: "-301.00", fees: "1.00"))

    assert_equal({ trades: 1, transactions: 0 }, process)

    entry = entry_for("buy_1")
    trade = entry.entryable
    assert_instance_of Trade, trade
    assert_equal securities(:aapl), trade.security
    assert_equal BigDecimal("2"), trade.qty
    assert_equal BigDecimal("150"), trade.price
    assert_equal BigDecimal("1"), trade.fee
    assert_equal BigDecimal("301"), entry.amount
    assert_equal "Buy", trade.investment_activity_label
    assert_equal Date.new(2026, 1, 6), entry.date
  end

  test "imports a sell with a negative quantity and an inflow" do
    store(trade("sell_1", side: "SELL", quantity: "-2", principalAmount: "320.00", netAmount: "319.50", fees: "0.50"))

    process

    entry = entry_for("sell_1")
    assert_equal BigDecimal("-2"), entry.entryable.qty
    assert_equal BigDecimal("160"), entry.entryable.price
    assert_equal BigDecimal("-319.50"), entry.amount
    assert_equal "Sell", entry.entryable.investment_activity_label
  end

  test "a trade without a net amount is costed from its principal and fee" do
    store(trade("buy_2", side: "BUY", quantity: "1", principalAmount: "150.00", netAmount: nil, fees: "1.00"))

    process

    assert_equal BigDecimal("151"), entry_for("buy_2").amount
  end

  test "imports cash movements with their labels and signs" do
    store(
      money_movement("dep_1", "DEPOSIT", netAmount: "500.00"),
      money_movement("wd_1", "WITHDRAWAL", netAmount: "-200.00"),
      money_movement("int_1", "INTEREST", netAmount: "1.10"),
      money_movement("fee_1", "FEE", netAmount: nil, principalAmount: "2.00", direction: "OUTGOING"),
      money_movement("div_1", "DIVIDEND", netAmount: "3.30", symbol: "MSFT", securityType: "EQUITY")
    )

    assert_equal({ trades: 0, transactions: 5 }, process)

    assert_movement "dep_1", BigDecimal("-500"), "Contribution"
    assert_movement "wd_1", BigDecimal("200"), "Withdrawal"
    assert_movement "int_1", BigDecimal("-1.10"), "Interest"
    assert_movement "fee_1", BigDecimal("2"), "Fee"
    dividend = assert_movement("div_1", BigDecimal("-3.30"), "Dividend")
    assert_equal securities(:msft).id, dividend.entryable.extra["security_id"]
    assert_equal({ "id" => "div_1", "sub_type" => "DIVIDEND", "symbol" => "MSFT" }, dividend.entryable.extra["public_com"])
  end

  test "processing again updates the same entries" do
    store(money_movement("dep_1", "DEPOSIT", netAmount: "500.00"), trade("buy_1", side: "BUY", quantity: "2", principalAmount: "-300.00", netAmount: "-300.00"))

    process
    assert_no_difference -> { @account.entries.count } do
      process
    end
  end

  test "position adjustments, unknown movements and zero amounts are left out" do
    store(
      { id: "adj_1", timestamp: "2026-01-06T15:00:00Z", type: "POSITION_ADJUSTMENT", subType: "MISC", symbol: "AAPL", quantity: "1" },
      money_movement("odd_1", "SOMETHING_NEW", netAmount: "5.00"),
      money_movement("zero_1", "INTEREST", netAmount: "0", principalAmount: "0"),
      money_movement("", "DEPOSIT", netAmount: "5.00"),
      trade("bad_1", side: "BUY", quantity: "0", principalAmount: "10.00", netAmount: "-10.00")
    )

    assert_equal({ trades: 0, transactions: 0 }, process)
    assert_empty @account.entries
  end

  test "an activity that fails to import is logged and the others still import" do
    store(money_movement("dep_1", "DEPOSIT", netAmount: "500.00"), money_movement("dep_2", "DEPOSIT", netAmount: "100.00"))
    Account::ProviderImportAdapter.any_instance.stubs(:import_transaction).with { |args| args[:external_id] == "public_com_dep_1" }.raises(StandardError, "boom")
    Account::ProviderImportAdapter.any_instance.stubs(:import_transaction).with { |args| args[:external_id] == "public_com_dep_2" }.returns(true)

    assert_difference -> { DebugLogEntry.where(provider_key: "public_com", source: "PublicComAccount::ActivitiesProcessor").count }, 1 do
      assert_equal({ trades: 0, transactions: 1 }, process)
    end
  end

  test "the date is the one in the family's time zone" do
    @family.update!(timezone: "America/Los_Angeles")
    store(money_movement("dep_late", "DEPOSIT", netAmount: "5.00", timestamp: "2026-01-07T03:00:00Z"))

    process

    assert_equal Date.new(2026, 1, 6), entry_for("dep_late").date
  end

  private

    def process
      PublicComAccount::ActivitiesProcessor.new(@public_com_account).process
    end

    def store(*activities)
      @public_com_account.update!(raw_activities_payload: activities)
    end

    def entry_for(id)
      @account.entries.find_by!(external_id: "public_com_#{id}", source: "public_com")
    end

    def assert_movement(id, amount, label)
      entry = entry_for(id)
      assert_equal amount, entry.amount, "amount of #{id}"
      assert_equal label, entry.entryable.investment_activity_label, "label of #{id}"
      entry
    end

    def trade(id, side:, quantity:, principalAmount:, netAmount:, fees: "0")
      {
        id: id,
        timestamp: "2026-01-06T15:00:00Z",
        type: "TRADE",
        subType: "TRADE",
        accountNumber: "5OPU0001",
        symbol: "AAPL",
        securityType: "EQUITY",
        side: side,
        description: "#{side.capitalize} AAPL",
        quantity: quantity,
        principalAmount: principalAmount,
        netAmount: netAmount,
        fees: fees,
        direction: side == "BUY" ? "OUTGOING" : "INCOMING"
      }.compact
    end

    def money_movement(id, sub_type, netAmount:, principalAmount: nil, direction: nil, symbol: nil, securityType: nil, timestamp: "2026-01-06T15:00:00Z")
      {
        id: id,
        timestamp: timestamp,
        type: "MONEY_MOVEMENT",
        subType: sub_type,
        accountNumber: "5OPU0001",
        netAmount: netAmount,
        principalAmount: principalAmount,
        direction: direction,
        symbol: symbol,
        securityType: securityType
      }.compact
    end
end
