# frozen_string_literal: true

# Reads a Public connection's accounts, then the portfolio and the transaction
# history of each linked account, into PublicComAccount snapshots. Processing
# them into Sure's accounts is PublicComAccount::Processor's job.
class PublicComItem::Importer
  # How far back the first history import reads when the connection names no
  # start date.
  DEFAULT_HISTORY_LOOKBACK = 1.year
  # Later imports re-read this far before the last one, so a transaction Public
  # posts late is still picked up.
  HISTORY_OVERLAP = 7.days

  attr_reader :public_com_item, :public_com_provider, :sync_start_date

  def initialize(public_com_item, public_com_provider:, sync_start_date: nil)
    @public_com_item = public_com_item
    @public_com_provider = public_com_provider
    @sync_start_date = sync_start_date
  end

  def import
    accounts_data = fetch_accounts
    return failed_result("Failed to fetch accounts") if accounts_data.nil?

    public_com_item.upsert_public_com_snapshot!(accounts_data.map { |account| PublicComAccount.snapshot_payload(account) })

    account_result = import_accounts(accounts_data)
    activity_result = import_linked_accounts

    success = account_result[:accounts_failed].zero? && activity_result[:transactions_failed].zero?
    public_com_item.update!(status: :good) if success

    { success: success, **account_result, **activity_result }
  end

  private

    def fetch_accounts
      public_com_provider.get_accounts.map(&:with_indifferent_access)
    rescue Provider::PublicCom::PublicComError => e
      mark_requires_update_if_credentials_error(e)
      # A rejected secret key fails the sync instead of completing it with nothing imported.
      raise if credentials_error?(e)

      capture_import_failure("Failed to fetch accounts", error: e)
      nil
    end

    def import_accounts(accounts_data)
      existing_ids = public_com_item.public_com_accounts.pluck(:account_id)
      accounts_created = 0
      accounts_updated = 0
      accounts_failed = 0

      accounts_data.each do |account_data|
        account_id = account_data[:accountId].to_s
        next if account_id.blank?

        public_com_account = public_com_item.public_com_accounts.find_or_initialize_by(account_id: account_id)
        public_com_account.upsert_public_com_snapshot!(account_data)

        if existing_ids.include?(account_id)
          accounts_updated += 1
        else
          accounts_created += 1
        end
      rescue => e
        accounts_failed += 1
        capture_import_failure("Failed to import account", error: e, account_id: account_id.presence)
      end

      { accounts_created: accounts_created, accounts_updated: accounts_updated, accounts_failed: accounts_failed }
    end

    def import_linked_accounts
      transactions_imported = 0
      transactions_failed = 0

      public_com_item.public_com_accounts.joins(:account).merge(Account.visible).find_each do |public_com_account|
        import_portfolio(public_com_account)
        transactions_imported += import_history(public_com_account)
      rescue => e
        raise if credentials_error?(e)

        transactions_failed += 1
        capture_import_failure("Failed to import account data", error: e, public_com_account: public_com_account)
      end

      { transactions_imported: transactions_imported, transactions_failed: transactions_failed }
    end

    def import_portfolio(public_com_account)
      portfolio = public_com_provider.get_portfolio(public_com_account.account_id)

      public_com_account.upsert_portfolio_snapshot!(
        current_balance: total_value(portfolio),
        cash_balance: parse_decimal(portfolio[:cash]) || BigDecimal("0"),
        positions: Array(portfolio[:positions]).map { |position| position.to_h }
      )
    rescue Provider::PublicCom::PublicComError => e
      mark_requires_update_if_credentials_error(e)
      raise
    end

    # Public answers 403 for history when the key's permissions leave it out;
    # balances and holdings still import, so this is logged and the sync goes on.
    def import_history(public_com_account)
      start_time = history_start_time(public_com_account)
      transactions = public_com_provider.get_history(public_com_account.account_id, start_time: start_time)
      known_ids = Array(public_com_account.raw_activities_payload).map { |transaction| transaction["id"] }.to_set

      public_com_account.upsert_activities_snapshot!(transactions)
      transactions.count { |transaction| !known_ids.include?(transaction.with_indifferent_access[:id]) }
    rescue Provider::PublicCom::PublicComError => e
      mark_requires_update_if_credentials_error(e)
      raise unless e.error_type == :access_forbidden

      capture_import_failure("History not available for this secret key", error: e, public_com_account: public_com_account, level: "warn")
      0
    end

    def history_start_time(public_com_account)
      return sync_start_date.in_time_zone if sync_start_date.present?
      return public_com_account.last_activities_sync - HISTORY_OVERLAP if public_com_account.last_activities_sync.present?

      public_com_item.sync_start_date || DEFAULT_HISTORY_LOOKBACK.ago
    end

    # totalAccountValue is the account's value including cash; the equity
    # breakdown adds up to the same figure when it is missing.
    def total_value(portfolio)
      parse_decimal(portfolio[:totalAccountValue]) ||
        Array(portfolio[:equity]).sum(BigDecimal("0")) { |equity| parse_decimal(equity.with_indifferent_access[:value]) || 0 }
    end

    def parse_decimal(value)
      return nil if value.blank?

      BigDecimal(value.to_s)
    rescue ArgumentError
      nil
    end

    def credentials_error?(error)
      error.is_a?(Provider::PublicCom::PublicComError) && error.error_type == :unauthorized
    end

    def mark_requires_update_if_credentials_error(error)
      return unless credentials_error?(error)

      public_com_item.update!(status: :requires_update)
    rescue => update_error
      Rails.logger.error "PublicComItem::Importer - Failed to update item status: #{update_error.message}"
    end

    # Failures the import swallows, for the debug log. Credential errors are
    # re-raised instead, and the syncer logs those.
    def capture_import_failure(message, error:, public_com_account: nil, account_id: public_com_account&.account_id, level: "error")
      Rails.logger.error "PublicComItem::Importer - #{message}: #{error.class} - #{error.message}"

      DebugLogEntry.capture(
        category: "provider_sync_error",
        level: level,
        message: message,
        source: self.class.name,
        provider_key: "public_com",
        family: public_com_item.family,
        account_provider: public_com_account&.account_provider,
        metadata: {
          public_com_item_id: public_com_item.id,
          account_id: account_id,
          error_class: error.class.name,
          error_type: error.try(:error_type),
          http_status: error.try(:http_status),
          error_message: error.message.lines.first&.chomp
        }.compact
      )
    end

    def failed_result(error)
      {
        success: false,
        error: error,
        accounts_created: 0,
        accounts_updated: 0,
        accounts_failed: 0,
        transactions_imported: 0,
        transactions_failed: 0
      }
    end
end
