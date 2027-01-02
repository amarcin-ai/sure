# frozen_string_literal: true

module Family::PublicComConnectable
  extend ActiveSupport::Concern

  included do
    has_many :public_com_items, dependent: :destroy
  end

  def can_connect_public_com?
    true
  end

  def create_public_com_item!(secret_key:, item_name: nil)
    public_com_item = public_com_items.create!(
      name: item_name.presence || I18n.t("public_com_items.default_connection_name"),
      secret_key: secret_key
    )

    public_com_item.sync_later

    public_com_item
  end

  def has_public_com_credentials?
    public_com_items.active.with_credentials.exists?
  end
end
