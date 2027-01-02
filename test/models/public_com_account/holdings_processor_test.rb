# frozen_string_literal: true

require "test_helper"

class PublicComAccount::HoldingsProcessorTest < ActiveSupport::TestCase
  setup do
    @family = families(:dylan_family)
    @public_com_account = public_com_accounts(:brokerage)
    @account = @family.accounts.create!(name: "Brokerage", balance: 0, cash_balance: 0, currency: "USD", accountable: Investment.new(subtype: "brokerage"))
    AccountProvider.create!(account: @account, provider: @public_com_account)
    @public_com_account.reload
  end

  test "imports a share position with its value, price and cost basis" do
    @public_com_account.update!(raw_holdings_payload: [
      {
        instrument: { symbol: "AAPL", name: "Apple Inc.", type: "EQUITY" },
        quantity: "4",
        currentValue: "800.00",
        costBasis: { totalCost: "600.00", unitCost: "150.00" }
      }
    ])

    assert_equal 1, process

    holding = @account.holdings.find_by!(security: securities(:aapl))
    assert_equal BigDecimal("4"), holding.qty
    assert_equal BigDecimal("800"), holding.amount
    assert_equal BigDecimal("200"), holding.price
    assert_equal BigDecimal("150"), holding.cost_basis
    assert_equal Date.current, holding.date
    assert_equal "public_com_position_5OPU0001_AAPL_#{Date.current}", holding.external_id
    assert_equal @public_com_account.account_provider.id, holding.account_provider_id
  end

  test "an option position becomes an offline security priced per contract" do
    @public_com_account.update!(raw_holdings_payload: [
      { instrument: { symbol: "AAPL260116C00200000", name: "AAPL Jan 2026 200 Call", type: "OPTION" }, quantity: "2", currentValue: "300.00" }
    ])

    assert_equal 1, process

    security = Security.find_by!(ticker: "AAPL260116C00200000")
    assert security.offline?
    assert_equal "AAPL Jan 2026 200 Call", security.name
    assert_equal BigDecimal("150"), @account.holdings.find_by!(security: security).price
  end

  test "a crypto position uses the crypto ticker convention" do
    @public_com_account.update!(raw_holdings_payload: [
      { instrument: { symbol: "BTC", name: "Bitcoin", type: "CRYPTO" }, quantity: "0.01", currentValue: "950.00" }
    ])

    assert_equal 1, process
    assert @account.holdings.joins(:security).exists?(securities: { ticker: "CRYPTO:BTC" })
  end

  test "short, empty and unreadable positions are left out" do
    @public_com_account.update!(raw_holdings_payload: [
      { instrument: { symbol: "MSFT", type: "EQUITY" }, quantity: "-3", currentValue: "-900.00" },
      { instrument: { symbol: "MSFT", type: "EQUITY" }, quantity: "0", currentValue: "0" },
      { instrument: { symbol: "MSFT", type: "EQUITY" }, quantity: "abc", currentValue: "10" },
      { instrument: {}, quantity: "1", currentValue: "10" }
    ])

    assert_equal 0, process
    assert_empty @account.holdings
  end

  test "no positions import nothing" do
    @public_com_account.update!(raw_holdings_payload: [])

    assert_equal 0, process
  end

  test "a position that fails to import is logged and the rest still import" do
    @public_com_account.update!(raw_holdings_payload: [
      { instrument: { symbol: "MSFT", type: "EQUITY" }, quantity: "1", currentValue: "400.00" },
      { instrument: { symbol: "AAPL", type: "EQUITY" }, quantity: "1", currentValue: "200.00" }
    ])
    Account::ProviderImportAdapter.any_instance.stubs(:import_holding).with { |args| args[:security] == securities(:msft) }.raises(StandardError, "boom")
    Account::ProviderImportAdapter.any_instance.stubs(:import_holding).with { |args| args[:security] == securities(:aapl) }.returns(true)

    assert_difference -> { DebugLogEntry.where(provider_key: "public_com", source: "PublicComAccount::HoldingsProcessor").count }, 1 do
      assert_equal 1, process
    end
  end

  private

    def process
      PublicComAccount::HoldingsProcessor.new(@public_com_account).process
    end
end
