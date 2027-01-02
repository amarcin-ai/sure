# frozen_string_literal: true

# Imports today's holdings from the stored Public portfolio.
class PublicComAccount::HoldingsProcessor
  include PublicComAccount::DataHelpers

  def initialize(public_com_account)
    @public_com_account = public_com_account
  end

  # The number of positions imported.
  def process
    return 0 unless account.present?

    date = Date.current
    Array(@public_com_account.raw_holdings_payload).count do |position|
      process_position(position.with_indifferent_access, date)
    end
  end

  private

    def account
      @public_com_account.current_account
    end

    def import_adapter
      @import_adapter ||= Account::ProviderImportAdapter.new(account)
    end

    def process_position(position, date)
      instrument = (position[:instrument] || {}).with_indifferent_access
      symbol = instrument[:symbol].to_s
      return false if symbol.blank?

      quantity = parse_decimal(position[:quantity])
      value = parse_decimal(position[:currentValue])
      # Holdings cannot be negative, so short positions are left out.
      return false unless quantity&.positive? && value && !value.negative?

      security = resolve_security(symbol, instrument[:type], instrument[:name])
      return false unless security

      # The value already carries any contract multiplier, so the price is per
      # unit held: per share, or per option contract.
      price = value / quantity
      total_cost = parse_decimal(position.dig(:costBasis, :totalCost))

      import_adapter.import_holding(
        security: security,
        quantity: quantity,
        amount: value,
        currency: @public_com_account.currency,
        date: date,
        price: price,
        cost_basis: total_cost && total_cost / quantity,
        external_id: "public_com_position_#{@public_com_account.account_id}_#{symbol}_#{date}",
        source: "public_com",
        account_provider_id: @public_com_account.account_provider&.id,
        delete_future_holdings: false
      )

      true
    rescue => e
      DebugLogEntry.capture(
        category: "provider_sync_error",
        level: "error",
        message: "Failed to process position",
        source: self.class.name,
        provider_key: "public_com",
        family: @public_com_account.public_com_item.family,
        account_provider: @public_com_account.account_provider,
        metadata: { symbol: symbol, public_com_account_id: @public_com_account.id, error_class: e.class.name, error_message: e.message.lines.first&.chomp }
      )
      false
    end
end
