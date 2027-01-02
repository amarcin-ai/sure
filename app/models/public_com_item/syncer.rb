# frozen_string_literal: true

class PublicComItem::Syncer < ProviderItem::Syncer
  private

    def credentials_error?(error)
      error.is_a?(Provider::PublicCom::PublicComError) && error.error_type == :unauthorized
    end
end
