class Provider::PublicComAdapter < Provider::Base
  include Provider::Syncable
  include Provider::InstitutionMetadata

  # Register this adapter with the factory
  Provider::Factory.register("PublicComAccount", self)
  declares_connection key: "public_com", name: "Public", panel: true,
                      metadata: { region: "US", kinds: %w[Investment], maturity: :alpha, logo_text: "PU", logo_color: "#111827", domain: "public.com" },
                      lists: {
                        settings_page: %i[active ordered],
                        settings_panel: ->(items) { items.active.ordered.includes(:syncs, :public_com_accounts) },
                        accounts_index: ->(items) { items.ordered.with_attached_logo.includes(:accounts, public_com_accounts: :account_provider) }
                      }

  def self.supported_account_types
    %w[Investment]
  end

  # Returns connection configurations for this provider
  def self.connection_configs(family:)
    return [] unless family.can_connect_public_com?

    public_com_items = family.public_com_items.active.with_credentials.ordered

    return [ connection_config_for(nil) ] if public_com_items.empty?

    public_com_items.map { |public_com_item| connection_config_for(public_com_item) }
  end

  def provider_name
    "public_com"
  end

  # Build a Public provider instance with family-specific credentials
  # @param family [Family] The family to get credentials for (required)
  # @return [Provider::PublicCom, nil] Returns nil if credentials are not configured
  def self.build_provider(family: nil, public_com_item_id: nil)
    return nil unless family.present?

    PublicComItem.resolve_for(family: family, public_com_item_id: public_com_item_id)&.public_com_provider
  end

  def self.connection_config_for(public_com_item)
    path_params = ->(extra = {}) do
      public_com_item.present? ? extra.merge(public_com_item_id: public_com_item.id) : extra
    end

    {
      key: public_com_item.present? ? "public_com_#{public_com_item.id}" : "public_com",
      name: public_com_item.present? ? I18n.t("public_com_items.provider_connection.name", name: public_com_item.name) : I18n.t("public_com_items.provider_connection.default_name"),
      description: public_com_item.present? ? I18n.t("public_com_items.provider_connection.description", name: public_com_item.name) : I18n.t("public_com_items.provider_connection.default_description"),
      can_connect: true,
      new_account_path: ->(accountable_type, return_to) {
        Rails.application.routes.url_helpers.select_accounts_public_com_items_path(
          path_params.call(accountable_type: accountable_type, return_to: return_to)
        )
      },
      existing_account_path: ->(account_id) {
        Rails.application.routes.url_helpers.select_existing_account_public_com_items_path(
          path_params.call(account_id: account_id)
        )
      }
    }
  end
  private_class_method :connection_config_for

  def sync_path
    Rails.application.routes.url_helpers.sync_public_com_item_path(item)
  end

  def item
    provider_account.public_com_item
  end

  def can_delete_holdings?
    false
  end

  def institution_domain
    metadata = provider_account.institution_metadata
    return nil unless metadata.present?

    domain = metadata["domain"]
    url = metadata["url"]

    # Derive domain from URL if missing
    if domain.blank? && url.present?
      begin
        domain = URI.parse(url).host&.gsub(/^www\./, "")
      rescue URI::InvalidURIError
        Rails.logger.warn("Invalid institution URL for Public account #{provider_account.id}: #{url}")
      end
    end

    domain
  end

  def institution_name
    metadata = provider_account.institution_metadata

    metadata&.dig("name") || item&.institution_name
  end

  def institution_url
    metadata = provider_account.institution_metadata

    metadata&.dig("url") || item&.institution_url
  end

  def institution_color
    item&.institution_color
  end
end
