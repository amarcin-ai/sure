# frozen_string_literal: true

require "uri"
require "test_helper"

class Provider::PublicComAdapterTest < ActiveSupport::TestCase
  test "supports only Investment accounts" do
    assert_equal %w[Investment], Provider::PublicComAdapter.supported_account_types
  end

  test "returns the fallback connection config when the family has no connection" do
    configs = Provider::PublicComAdapter.connection_configs(family: families(:empty))

    assert_equal [ "public_com" ], configs.map { |config| config[:key] }
    assert_equal I18n.t("public_com_items.provider_connection.default_name"), configs.first[:name]
  end

  test "returns one connection config per credentialed connection" do
    family = families(:dylan_family)
    first = public_com_items(:one)
    second = family.public_com_items.create!(name: "Joint", secret_key: "joint_secret")

    configs = Provider::PublicComAdapter.connection_configs(family: family)

    assert_equal [ "public_com_#{second.id}", "public_com_#{first.id}" ], configs.map { |config| config[:key] }
    assert_equal I18n.t("public_com_items.provider_connection.name", name: "Joint"), configs.first[:name]

    uri = URI.parse(configs.first[:new_account_path].call("Investment", "/accounts"))
    assert_equal "/public_com_items/select_accounts", uri.path
    assert_includes uri.query, "public_com_item_id=#{second.id}"
  end

  test "build_provider resolves the family's connection" do
    assert_instance_of Provider::PublicCom, Provider::PublicComAdapter.build_provider(family: families(:dylan_family))
    assert_nil Provider::PublicComAdapter.build_provider(family: families(:empty))
    assert_nil Provider::PublicComAdapter.build_provider(family: nil)
  end

  test "reports Public as the institution of its accounts" do
    public_com_account = public_com_accounts(:brokerage)
    public_com_account.update!(institution_metadata: PublicComAccount::INSTITUTION_METADATA)
    adapter = Provider::PublicComAdapter.new(public_com_account)

    assert_equal "Public", adapter.institution_name
    assert_equal "public.com", adapter.institution_domain
    assert_equal "https://public.com", adapter.institution_url
    assert_equal "public_com", adapter.provider_name
    assert_not adapter.can_delete_holdings?
  end
end
