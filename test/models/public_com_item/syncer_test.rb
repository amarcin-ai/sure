# frozen_string_literal: true

require "test_helper"

class PublicComItem::SyncerTest < ActiveSupport::TestCase
  setup do
    @item = public_com_items(:one)
    @public_com_account = public_com_accounts(:brokerage)
  end

  test "passes the sync window start date to the importer" do
    window_start_date = Date.new(2026, 2, 1)
    sync = @item.syncs.create!(window_start_date: window_start_date)
    @item.expects(:import_latest_public_com_data).with(sync_start_date: window_start_date).returns(success: true)

    PublicComItem::Syncer.new(@item).perform_sync(sync)
  end

  test "a rejected secret key fails the sync with advice and flags the connection" do
    Provider::PublicCom.any_instance.stubs(:get_accounts)
                       .raises(Provider::PublicCom::PublicComError.new("Public rejected the secret key", :unauthorized, http_status: 401))
    sync = Sync.create!(syncable: @item)

    sync.perform

    assert sync.reload.failed?, "expected the sync to fail, was #{sync.status}"
    assert_equal I18n.t("public_com_items.syncer.credentials_invalid"), sync.error
    assert @item.reload.requires_update?
  end

  test "a Public outage fails the sync without flagging the credentials" do
    Provider::PublicCom.any_instance.stubs(:get_accounts)
                       .raises(Provider::PublicCom::PublicComError.new("Service unavailable", :unavailable, http_status: 503))
    sync = Sync.create!(syncable: @item)

    sync.perform

    assert sync.reload.failed?
    assert_not_equal I18n.t("public_com_items.syncer.credentials_invalid"), sync.error
    assert @item.reload.good?
  end

  test "a full sync imports a linked account's balance, holdings and history" do
    SyncJob.stubs(:perform_later)
    account = @item.family.accounts.create!(name: "Brokerage", balance: 0, currency: "USD", accountable: Investment.new(subtype: "brokerage"))
    AccountProvider.create!(account: account, provider: @public_com_account)
    Provider::PublicCom.any_instance.stubs(:get_accounts).returns([ { accountId: "5OPU0001", accountType: "BROKERAGE" } ])
    Provider::PublicCom.any_instance.stubs(:get_portfolio).returns(
      totalAccountValue: "1100.00",
      cash: "100.00",
      positions: [ { instrument: { symbol: "AAPL", name: "Apple Inc.", type: "EQUITY" }, quantity: "5", currentValue: "1000.00" } ]
    )
    Provider::PublicCom.any_instance.stubs(:get_history).returns([
      { id: "dep_1", timestamp: 3.days.ago.utc.iso8601, type: "MONEY_MOVEMENT", subType: "DEPOSIT", netAmount: "1000.00", direction: "INCOMING" }
    ])

    sync = @item.syncs.create!.tap(&:perform).reload
    assert_equal [ account.id ], sync.children.pluck(:syncable_id)
    sync.children.each(&:perform)
    assert_predicate sync.reload, :completed?

    account.reload
    assert_equal BigDecimal("1100.00"), account.balance
    assert_equal BigDecimal("100.00"), account.cash_balance
    assert_equal BigDecimal("5"), account.holdings.find_by!(security: securities(:aapl)).qty
    deposit = account.entries.find_by!(external_id: "public_com_dep_1", source: "public_com")
    assert_equal BigDecimal("-1000.00"), deposit.amount
    assert_equal "Contribution", deposit.entryable.investment_activity_label
  end
end
