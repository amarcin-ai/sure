# frozen_string_literal: true

class PublicComAccount::Processor
  attr_reader :public_com_account

  def initialize(public_com_account)
    @public_com_account = public_com_account
  end

  def process
    return unless account.present?

    # Capture the reading's date before the import can cross midnight.
    date = Date.current

    total_balance = update_account_balance!
    holdings = PublicComAccount::HoldingsProcessor.new(public_com_account).process
    activities = PublicComAccount::ActivitiesProcessor.new(public_com_account).process

    # Anchor the reported balance after importing, so the previous reading can be
    # judged against a complete ledger. See Account::CurrentBalanceManager.
    account.set_current_balance(total_balance, date: date)

    account.broadcast_sync_complete

    { holdings: holdings, **activities }
  end

  private

    def account
      @account ||= public_com_account.current_account
    end

    def update_account_balance!
      total_balance = public_com_account.current_balance || 0

      account.assign_attributes(
        balance: total_balance,
        cash_balance: public_com_account.cash_balance || 0,
        currency: public_com_account.currency
      )
      account.save!

      total_balance
    end
end
