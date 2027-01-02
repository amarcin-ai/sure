# frozen_string_literal: true

require "test_helper"

class PublicComAccount::DataHelpersTest < ActiveSupport::TestCase
  class Helper
    include PublicComAccount::DataHelpers

    public :parse_decimal, :parse_date, :resolve_security
  end

  setup do
    @helper = Helper.new
  end

  test "parse_decimal reads Public's decimal strings" do
    assert_equal BigDecimal("1234.5678"), @helper.parse_decimal("1234.5678")
    assert_equal BigDecimal("-12.5"), @helper.parse_decimal(" -12.5 ")
    assert_nil @helper.parse_decimal(nil)
    assert_nil @helper.parse_decimal("")
    assert_nil @helper.parse_decimal("n/a")
  end

  test "parse_date takes the date in the family's time zone" do
    family = families(:dylan_family)
    family.timezone = "America/Los_Angeles"

    assert_equal Date.new(2026, 1, 6), @helper.parse_date("2026-01-07T03:00:00Z", family: family)
    assert_equal Date.new(2026, 1, 7), @helper.parse_date("2026-01-07T03:00:00Z")
    assert_nil @helper.parse_date("not a date")
    assert_nil @helper.parse_date(nil)
  end

  test "resolve_security finds listed shares" do
    assert_equal securities(:aapl), @helper.resolve_security(" aapl ", "EQUITY")
  end

  test "resolve_security keeps instruments no price provider quotes offline" do
    bond = @helper.resolve_security("912797LB1", "BOND", "US Treasury Bill")

    assert bond.offline?
    assert_equal "912797LB1", bond.ticker
    assert_equal "US Treasury Bill", bond.name
    assert_equal bond, @helper.resolve_security("912797LB1", "BOND")
  end

  test "resolve_security prefixes crypto symbols" do
    assert_equal "CRYPTO:ETH", @helper.resolve_security("ETH", "CRYPTO").ticker
  end

  test "resolve_security returns nil without a symbol" do
    assert_nil @helper.resolve_security(" ", "EQUITY")
  end
end
