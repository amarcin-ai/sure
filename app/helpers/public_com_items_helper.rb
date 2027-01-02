# frozen_string_literal: true

module PublicComItemsHelper
  def public_com_account_options(accounts)
    accounts.map do |account|
      data = account.with_indifferent_access

      ProviderItem::AccountSelectionComponent::Option.new(
        id: data[:id],
        name: PublicComAccount.name_for(data),
        metadata: public_com_account_metadata(data)
      )
    end
  end

  def public_com_account_metadata(account_data)
    account_id = account_data[:accountId].presence || account_data[:id]
    parts = [
      t("public_com_items.account_metadata.provider"),
      public_com_account_type_label(account_data[:accountType]),
      (t("public_com_items.account_metadata.masked_id", last_four: account_id.to_s.last(4)) if account_id.present?)
    ].compact

    parts.join(t("public_com_items.account_metadata.separator"))
  end

  # Every Public account holds investments or investable cash, so setup starts on Investment.
  def public_com_account_setup_defaults(public_com_accounts)
    public_com_accounts.to_h do |public_com_account|
      [ public_com_account.id, { account_type: "Investment", depository_subtype: "" } ]
    end
  end

  private
    def public_com_account_type_label(account_type)
      return nil if account_type.blank?

      t("public_com_items.account_types.#{account_type.to_s.downcase}", default: account_type.to_s.titleize)
    end
end
