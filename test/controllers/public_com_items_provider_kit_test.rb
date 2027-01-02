# frozen_string_literal: true

require "test_helper"

class PublicComItemsProviderKitTest < ActionDispatch::IntegrationTest
  include ProviderItemsControllerTests

  private
    # The shared setup test expects the type's default subtype when the submitted
    # one is refused. A Public account with a known type starts as its matching
    # Investment subtype instead, so this connection's account has no type.
    def provider_item
      @provider_item ||= PublicComItem.create!(family: families(:dylan_family), name: "Kit Public", secret_key: "kit_public_secret").tap do |item|
        item.public_com_accounts.create!(account_id: "5OPUKIT1", name: "Kit account", currency: "USD", current_balance: 0)
      end
    end
end
