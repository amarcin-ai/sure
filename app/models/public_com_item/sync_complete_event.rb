# frozen_string_literal: true

class PublicComItem::SyncCompleteEvent
  attr_reader :public_com_item

  def initialize(public_com_item)
    @public_com_item = public_com_item
  end

  def broadcast
    public_com_item.accounts.each do |account|
      account.broadcast_sync_complete
    end

    public_com_item.family.broadcast_sync_complete
  end
end
