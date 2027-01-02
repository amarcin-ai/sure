# frozen_string_literal: true

# Lists, links and sets up Public accounts. ProviderItem::AccountFlow does the
# work; the hooks below supply what only Public knows.
class PublicComItem::AccountFlow < ProviderItem::AccountFlow
  SelectionResult = Class.new(superclass::SelectionResult) do
    def public_com_item = item
  end

  def self.cache_sensitive_params
    %i[secret_key]
  end

  def initialize(family:, public_com_item_id: nil, public_com_item: nil, item_id: nil, item: nil)
    super(family: family, item_id: public_com_item_id || item_id, item: public_com_item || item)
  end

  alias_method :public_com_item, :item
  alias_method :public_com_item_id, :item_id
  alias_method :unlinked_public_com_accounts, :unlinked_provider_accounts

  def link_existing_account_result(account:, public_com_account_id: nil, provider_account_id: nil)
    super(account: account, provider_account_id: public_com_account_id || provider_account_id)
  end

  def link_existing_account!(account:, public_com_account_id: nil, provider_account_id: nil)
    super(account: account, provider_account_id: public_com_account_id || provider_account_id)
  end

  private

    def provider_error_class
      Provider::PublicCom::PublicComError
    end

    def resolve_item(id)
      PublicComItem.resolve_for(family: family, public_com_item_id: id)
    end

    # Public names an account's id accountId; the kit reads it as id.
    def fetch_accounts
      provider = public_com_item&.public_com_provider
      raise NoApiTokenError unless provider.present?

      provider.get_accounts.filter_map do |account|
        data = account.with_indifferent_access
        data.merge(id: data[:accountId].to_s) if data[:accountId].present?
      end
    end

    # The account's history is imported, so its balance is reconstructed back
    # from the value Public reports today rather than from an opening anchor.
    def anchor_new_accounts?
      false
    end

    def upsert_provider_account!(account_id, account_data)
      public_com_account = public_com_item.public_com_accounts.find_or_initialize_by(account_id: account_id.to_s)
      public_com_account.upsert_public_com_snapshot!(account_data)
      public_com_account
    end

    def provider_account_snapshot_changed?(public_com_account, account_data)
      snapshot = account_data.with_indifferent_access

      public_com_account.name != PublicComAccount.name_for(snapshot) ||
        public_com_account.account_type != snapshot[:accountType] ||
        public_com_account.raw_payload != PublicComAccount.snapshot_payload(snapshot)
    end
end
