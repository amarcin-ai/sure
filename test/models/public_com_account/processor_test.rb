# frozen_string_literal: true

require "test_helper"

class PublicComAccount::ProcessorTest < ActiveSupport::TestCase
  setup do
    @family = families(:dylan_family)
    @public_com_account = public_com_accounts(:brokerage)
    @account = @family.accounts.create!(name: "Brokerage", balance: 0, cash_balance: 0, currency: "USD", accountable: Investment.new(subtype: "brokerage"))
    AccountProvider.create!(account: @account, provider: @public_com_account)
    @public_com_account.reload
  end

  test "sets the account balance and cash from the portfolio and imports holdings and history" do
    @public_com_account.update!(
      current_balance: 1100,
      cash_balance: 100,
      raw_holdings_payload: [ { instrument: { symbol: "AAPL", type: "EQUITY" }, quantity: "5", currentValue: "1000.00" } ],
      raw_activities_payload: [ { id: "int_1", timestamp: "2026-01-31T12:00:00Z", type: "MONEY_MOVEMENT", subType: "INTEREST", netAmount: "1.25" } ]
    )

    result = PublicComAccount::Processor.new(@public_com_account).process

    assert_equal({ holdings: 1, trades: 0, transactions: 1 }, result)
    @account.reload
    assert_equal BigDecimal("1100"), @account.balance
    assert_equal BigDecimal("100"), @account.cash_balance
    assert_equal "USD", @account.currency
  end

  test "an account Public reports as empty is set to zero" do
    @account.update!(balance: 50, cash_balance: 50)
    @public_com_account.update!(current_balance: 0, cash_balance: 0, raw_holdings_payload: [], raw_activities_payload: [])

    result = PublicComAccount::Processor.new(@public_com_account).process

    assert_equal({ holdings: 0, trades: 0, transactions: 0 }, result)
    assert_equal BigDecimal("0"), @account.reload.balance
    assert_equal BigDecimal("0"), @account.cash_balance
  end

  test "does nothing for an unlinked account" do
    @account.account_providers.destroy_all

    assert_nil PublicComAccount::Processor.new(@public_com_account.reload).process
  end
end
