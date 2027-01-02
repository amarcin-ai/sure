# frozen_string_literal: true

# Imports the stored Public transaction history: trades as Sure trades, and
# cash movements (deposits, dividends, interest, fees and so on) as
# transactions. Position adjustments are left out: they change holdings
# without cash, and the portfolio snapshot already reports the holdings.
class PublicComAccount::ActivitiesProcessor
  include PublicComAccount::DataHelpers

  # Public's money movement subtypes and the activity label each is imported with.
  MONEY_MOVEMENT_LABELS = {
    "DEPOSIT" => "Contribution",
    "WITHDRAWAL_RETURNED" => "Contribution",
    "WITHDRAWAL" => "Withdrawal",
    "DEPOSIT_RETURNED" => "Withdrawal",
    "DIVIDEND" => "Dividend",
    "INTEREST" => "Interest",
    "FEE" => "Fee",
    "TRANSFER" => "Transfer",
    "TREASURY_BILL_TRANSFER" => "Transfer",
    "REWARD" => "Other",
    "MISC" => "Other"
  }.freeze

  def initialize(public_com_account)
    @public_com_account = public_com_account
  end

  def process
    return { trades: 0, transactions: 0 } unless account.present?

    trades = 0
    transactions = 0

    Array(@public_com_account.raw_activities_payload).each do |raw|
      activity = raw.with_indifferent_access

      case activity[:type].to_s.upcase
      when "TRADE"
        trades += 1 if process_trade(activity)
      when "MONEY_MOVEMENT"
        transactions += 1 if process_money_movement(activity)
      end
    end

    { trades: trades, transactions: transactions }
  end

  private

    def account
      @public_com_account.current_account
    end

    def family
      @public_com_account.public_com_item.family
    end

    def import_adapter
      @import_adapter ||= Account::ProviderImportAdapter.new(account)
    end

    def currency
      @public_com_account.currency
    end

    def process_trade(activity)
      return false if activity[:id].blank? || activity[:symbol].blank?

      quantity = parse_decimal(activity[:quantity])&.abs
      principal = parse_decimal(activity[:principalAmount])&.abs
      return false unless quantity&.positive? && principal

      security = resolve_security(activity[:symbol], activity[:securityType])
      return false unless security

      buy = activity[:side].to_s.upcase == "BUY"
      fee = parse_decimal(activity[:fees])&.abs || BigDecimal("0")
      signed_quantity = buy ? quantity : -quantity

      import_adapter.import_trade(
        external_id: external_id(activity),
        security: security,
        quantity: signed_quantity,
        price: principal / quantity,
        amount: trade_amount(activity, principal, fee, buy),
        currency: currency,
        date: activity_date(activity),
        source: "public_com",
        activity_label: buy ? "Buy" : "Sell",
        fee: fee
      )

      true
    rescue => e
      capture_failure("Failed to process trade", activity, e)
      false
    end

    def process_money_movement(activity)
      return false if activity[:id].blank?

      sub_type = activity[:subType].to_s.upcase
      label = MONEY_MOVEMENT_LABELS[sub_type]
      amount = signed_cash_amount(activity)
      return false unless label && amount && !amount.zero?

      security = resolve_security(activity[:symbol], activity[:securityType]) if sub_type == "DIVIDEND" && activity[:symbol].present?

      import_adapter.import_transaction(
        external_id: external_id(activity),
        amount: amount,
        currency: currency,
        date: activity_date(activity),
        name: activity[:description].presence || label,
        source: "public_com",
        investment_activity_label: label,
        extra: {
          security_id: security&.id,
          public_com: {
            id: activity[:id],
            sub_type: sub_type,
            symbol: activity[:symbol]
          }.compact
        }.compact,
        replace_extra_namespaces: [ "public_com" ]
      )

      true
    rescue => e
      capture_failure("Failed to process transaction", activity, e)
      false
    end

    # Public's net amount is signed from the account's side (a buy is negative,
    # fees included); Sure books outflows as positive amounts.
    def trade_amount(activity, principal, fee, buy)
      net = parse_decimal(activity[:netAmount])
      return -net if net && !net.zero?

      buy ? principal + fee : -(principal - fee)
    end

    def signed_cash_amount(activity)
      net = parse_decimal(activity[:netAmount])
      return -net if net && !net.zero?

      principal = parse_decimal(activity[:principalAmount])&.abs
      return nil unless principal

      activity[:direction].to_s.upcase == "OUTGOING" ? principal : -principal
    end

    def activity_date(activity)
      parse_date(activity[:timestamp], family: family) || Date.current
    end

    def external_id(activity)
      "public_com_#{activity[:id]}"
    end

    def capture_failure(message, activity, error)
      DebugLogEntry.capture(
        category: "provider_sync_error",
        level: "error",
        message: message,
        source: self.class.name,
        provider_key: "public_com",
        family: family,
        account_provider: @public_com_account.account_provider,
        metadata: {
          transaction_id: activity[:id],
          transaction_type: activity[:type],
          transaction_sub_type: activity[:subType],
          public_com_account_id: @public_com_account.id,
          error_class: error.class.name,
          error_message: error.message.lines.first&.chomp
        }.compact
      )
    end
end
