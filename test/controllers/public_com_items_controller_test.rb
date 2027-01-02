# frozen_string_literal: true

require "test_helper"

class PublicComItemsControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in users(:family_admin)
    SyncJob.stubs(:perform_later)
    @family = families(:dylan_family)
    @item = public_com_items(:one)
  end

  test "create adds a connection with the secret key and starts a sync" do
    assert_difference "PublicComItem.count", 1 do
      post public_com_items_url, params: { public_com_item: { name: "Joint", secret_key: "  joint_secret  " } }
    end

    assert_redirected_to accounts_path
    item = @family.public_com_items.find_by!(name: "Joint")
    assert_equal "joint_secret", item.secret_key
    assert_equal "test_public_secret_key", @item.reload.secret_key
  end

  test "create names a connection submitted without a name" do
    post public_com_items_url, params: { public_com_item: { name: " ", secret_key: "unnamed_secret" } }

    assert_equal I18n.t("public_com_items.default_connection_name"), @family.public_com_items.order(:created_at).last.name
  end

  test "create without a secret key adds nothing" do
    assert_no_difference "PublicComItem.count" do
      post public_com_items_url, params: { public_com_item: { name: "Joint", secret_key: "" } }
    end
  end

  test "update with a blank secret key keeps the stored key and does not resync" do
    PublicComItem.any_instance.expects(:sync_later).never

    patch public_com_item_url(@item), params: { public_com_item: { name: "Renamed", secret_key: "" } }

    assert_equal "Renamed", @item.reload.name
    assert_equal "test_public_secret_key", @item.secret_key
  end

  test "update with a new secret key clears the update flag and resyncs" do
    @item.update!(status: :requires_update)
    @item.store_access_token!("old_token", 10.minutes.from_now)
    PublicComItem.any_instance.expects(:sync_later).once

    patch public_com_item_url(@item), params: { public_com_item: { secret_key: " new_secret " } }

    @item.reload
    assert_equal "new_secret", @item.secret_key
    assert @item.good?
    assert_nil @item.access_token
  end

  test "another family's connection cannot be changed" do
    other = PublicComItem.create!(family: families(:empty), name: "Other", secret_key: "other_secret")

    patch public_com_item_url(other), params: { public_com_item: { secret_key: "hijacked" } }

    assert_response :not_found
    assert_equal "other_secret", other.reload.secret_key
  end

  test "the settings panel never renders the stored secret key" do
    get settings_providers_url

    assert_response :success
    assert_not_includes response.body, "test_public_secret_key"
  end
end
