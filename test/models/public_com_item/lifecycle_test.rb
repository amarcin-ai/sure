# frozen_string_literal: true

require "test_helper"

class PublicComItem::LifecycleTest < ActiveSupport::TestCase
  include ProviderItemLifecycleTests

  test "Public offers its accounts as investments only" do
    PublicComItem::AccountFlow.any_instance.stubs(:fetch_accounts).returns(api_accounts_for([ "ACC-1" ]))
    offered = ->(type) { PublicComItem::AccountFlow.new(family: provider_item.family, public_com_item: provider_item).select_accounts_result(accountable_type: type).available_accounts.map { |account| account[:id] } }

    with_memory_cache do
      assert_equal [ "ACC-1" ], offered.call("Investment")
      assert_empty offered.call("Depository")
    end
  end

  test "a new account takes the Investment subtype of its Public account type unless setup chose one" do
    provider_item.class.any_instance.stubs(:sync_later)
    PublicComItem::AccountFlow.any_instance.stubs(:fetch_accounts).returns([
      { id: "ROTH-1", accountId: "ROTH-1", accountType: "ROTH_IRA" },
      { id: "CASH-1", accountId: "CASH-1", accountType: "HIGH_YIELD" },
      { id: "IRA-1", accountId: "IRA-1", accountType: "TRADITIONAL_IRA" }
    ])
    flow = PublicComItem::AccountFlow.new(family: provider_item.family, public_com_item: provider_item)
    flow.import_accounts_with_user_facing_error
    accounts = provider_item.public_com_accounts.where(account_id: %w[ROTH-1 CASH-1 IRA-1]).index_by(&:account_id)

    flow.complete_setup!(
      account_types: accounts.values.to_h { |account| [ account.id.to_s, "Investment" ] },
      account_subtypes: { accounts["IRA-1"].id.to_s => "brokerage" }
    )

    assert_equal({ "ROTH-1" => "roth_ira", "CASH-1" => "cash_management", "IRA-1" => "brokerage" },
                 accounts.transform_values { |account| account.reload.account.accountable.subtype })
    assert_equal "Roth IRA", accounts["ROTH-1"].name
  end

  private
    def provider_item
      @provider_item ||= public_com_items(:one)
    end

    def other_provider_account
      @other_provider_account ||= mercury_accounts(:checking_account)
    end

    def selectable_accountable_type
      "Investment"
    end

    def provider_api_error
      @provider_api_error ||= Provider::PublicCom::PublicComError.new("Public is unavailable (get_accounts): HTTP 503", :unavailable, http_status: 503)
    end

    def api_accounts_for(account_ids)
      account_ids.map { |id| { id: id, accountId: id, displayName: "Public #{id}", accountType: "BROKERAGE" } }
    end
end
