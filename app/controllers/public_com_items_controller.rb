# frozen_string_literal: true

# Public's connections, served by ProviderItemsController through the
# provider_items route concern: managing them, linking their accounts and setting
# those accounts up.
class PublicComItemsController < ProviderItemsController
  private

    def item_params
      permitted = params.require(:public_com_item).permit(:name, :sync_start_date, :secret_key)
      # A blank secret on an edit keeps the stored one.
      permitted.delete(:secret_key) if @public_com_item&.persisted? && permitted[:secret_key].blank?
      permitted[:secret_key] = permitted[:secret_key].to_s.strip if permitted[:secret_key].present?
      permitted
    end

    def setup_requires_successful_fetch?
      true
    end

    def resync_on_new_credentials?
      true
    end
end
