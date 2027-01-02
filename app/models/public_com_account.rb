# frozen_string_literal: true

# One Public account (brokerage, IRA, high-yield cash and so on) as the API
# reports it, with the latest portfolio and the transaction history imported so far.
class PublicComAccount < ProviderAccount
  include Encryptable

  # Public reports every account in US dollars.
  CURRENCY = "USD"

  # The Investment subtype each Public account type starts as.
  INVESTMENT_SUBTYPES = {
    "BROKERAGE" => "brokerage",
    "JOINT" => "brokerage",
    "ENTITY" => "brokerage",
    "RIA_ASSET" => "brokerage",
    "BOND_ACCOUNT" => "brokerage",
    "TREASURY" => "brokerage",
    "HIGH_YIELD" => "cash_management",
    "TRADITIONAL_IRA" => "ira",
    "ROTH_IRA" => "roth_ira"
  }.freeze

  INSTITUTION_METADATA = {
    "name" => "Public",
    "domain" => "public.com",
    "url" => "https://public.com"
  }.freeze

  if encryption_ready?
    encrypts :raw_payload
    encrypts :raw_holdings_payload
    encrypts :raw_activities_payload
  end

  belongs_to :public_com_item

  validates :name, :currency, presence: true
  validates :account_id, uniqueness: { scope: :public_com_item_id }

  def self.name_for(account_data)
    data = account_data.with_indifferent_access
    data[:displayName].presence || I18n.t(
      "public_com_items.account_types.#{data[:accountType].to_s.downcase}",
      default: I18n.t("public_com_items.default_account_name")
    )
  end

  def self.currency_for(_account_data)
    CURRENCY
  end

  def self.investment_subtype_for(account_type)
    INVESTMENT_SUBTYPES[account_type.to_s.upcase]
  end

  def self.default_accountable_attributes(_accountable_type)
    {}
  end

  # The fields of an account payload worth keeping: the kit adds `id` for its own lookups.
  def self.snapshot_payload(account_data)
    account_data.with_indifferent_access.except(:id).to_h
  end

  # A new Investment account takes its subtype from Public's account type
  # unless the user chose one during setup.
  def new_account_attributes(accountable_type, attributes)
    return attributes unless accountable_type == "Investment"

    subtype = self.class.investment_subtype_for(account_type)
    accountable_attributes = attributes[:accountable_attributes].to_h
    return attributes if subtype.nil? || accountable_attributes[:subtype].present?

    attributes.merge(accountable_attributes: accountable_attributes.merge(subtype: subtype))
  end

  def upsert_public_com_snapshot!(account_data)
    snapshot = account_data.with_indifferent_access

    update!(
      account_id: snapshot[:accountId].presence&.to_s || account_id,
      name: self.class.name_for(snapshot),
      account_type: snapshot[:accountType],
      currency: CURRENCY,
      institution_metadata: INSTITUTION_METADATA,
      raw_payload: self.class.snapshot_payload(snapshot)
    )
  end

  # Stores the portfolio Public reports now. An empty account is stored too, so
  # positions that were sold off do not linger.
  def upsert_portfolio_snapshot!(current_balance:, cash_balance:, positions:)
    update!(
      current_balance: current_balance,
      cash_balance: cash_balance,
      raw_holdings_payload: Array(positions),
      last_holdings_sync: Time.current
    )
  end

  # Merges fetched transactions into those already stored, by Public's
  # transaction id, so a sync over a short window keeps the older history.
  def upsert_activities_snapshot!(transactions)
    stored = Array(raw_activities_payload).index_by { |transaction| transaction["id"] }
    fetched = Array(transactions).map { |transaction| transaction.with_indifferent_access.to_h }
                                 .select { |transaction| transaction["id"].present? }
                                 .index_by { |transaction| transaction["id"] }

    update!(
      raw_activities_payload: stored.merge(fetched).values,
      last_activities_sync: Time.current
    )
  end
end
