# frozen_string_literal: true

require "test_helper"

class PublicComItemTest < ActiveSupport::TestCase
  setup do
    @family = families(:dylan_family)
    @item = public_com_items(:one)
  end

  test "requires a secret key on create and strips it" do
    item = @family.public_com_items.build(name: "Joint", secret_key: "   ")
    assert_not item.valid?
    assert item.errors.added?(:secret_key, :blank)

    item.secret_key = "  joint_secret  "
    assert item.save
    assert_equal "joint_secret", item.reload.secret_key
  end

  test "a saved secret key cannot be blanked" do
    @item.secret_key = ""

    assert_not @item.valid?
    assert @item.errors.added?(:secret_key, :blank)
  end

  test "the cached access token is returned only while it has more than the refresh margin left" do
    @item.store_access_token!("cached_token", 10.minutes.from_now)
    assert_equal "cached_token", @item.reload.cached_access_token

    travel 10.minutes - Provider::PublicCom::ACCESS_TOKEN_REFRESH_MARGIN + 1.second do
      assert_nil @item.reload.cached_access_token
    end
  end

  test "a new secret key discards the token issued for the previous one" do
    @item.store_access_token!("cached_token", 10.minutes.from_now)

    @item.update!(name: "Renamed")
    assert_equal "cached_token", @item.reload.cached_access_token

    @item.update!(secret_key: "rotated_secret")
    @item.reload
    assert_nil @item.access_token
    assert_nil @item.access_token_expires_at
  end

  test "resolve_for finds the only credentialed item or the one asked for" do
    assert_equal @item, PublicComItem.resolve_for(family: @family)
    assert_equal @item, PublicComItem.resolve_for(family: @family, public_com_item_id: " #{@item.id} ")

    second = @family.public_com_items.create!(name: "Joint", secret_key: "joint_secret")
    assert_nil PublicComItem.resolve_for(family: @family)
    assert_equal second, PublicComItem.resolve_for(family: @family, public_com_item_id: second.id)
    assert_nil PublicComItem.resolve_for(family: families(:empty), public_com_item_id: second.id)
  end

  test "public_com_provider builds a client that uses the item as its token store" do
    provider = @item.public_com_provider

    assert_instance_of Provider::PublicCom, provider
    assert_nil @family.public_com_items.build(name: "Unsaved", secret_key: " ").public_com_provider
  end

  test "sync status summary counts linked and unlinked accounts" do
    assert_equal I18n.t("public_com_items.sync_status.synced_with_setup", linked: 0, unlinked: 1), @item.sync_status_summary

    account = @family.accounts.create!(name: "Brokerage", balance: 0, currency: "USD", accountable: Investment.new)
    AccountProvider.create!(account: account, provider: public_com_accounts(:brokerage))
    assert_equal I18n.t("public_com_items.sync_status.synced", count: 1), @item.sync_status_summary

    @item.public_com_accounts.destroy_all
    assert_equal I18n.t("public_com_items.sync_status.no_accounts"), @item.reload.sync_status_summary
  end

  test "institution summary names Public once its accounts are imported" do
    public_com_accounts(:brokerage).update!(institution_metadata: PublicComAccount::INSTITUTION_METADATA)

    assert_equal "Public", @item.institution_summary
  end

  test "secrets and snapshots are encrypted at rest" do
    skip "Encryption not configured" unless PublicComItem.encryption_ready?

    @item.store_access_token!("cached_token", 10.minutes.from_now)
    stored = PublicComItem.connection.select_one(
      PublicComItem.sanitize_sql([ "SELECT secret_key, access_token FROM public_com_items WHERE id = ?", @item.id ])
    )

    assert_not_includes stored["secret_key"], "test_public_secret_key"
    assert_not_includes stored["access_token"], "cached_token"
  end
end
