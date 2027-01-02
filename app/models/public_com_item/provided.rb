# frozen_string_literal: true

module PublicComItem::Provided
  extend ActiveSupport::Concern

  def public_com_provider
    return nil unless credentials_configured?

    Provider::PublicCom.new(secret_key: secret_key, token_store: self)
  end

  def syncer
    PublicComItem::Syncer.new(self)
  end
end
