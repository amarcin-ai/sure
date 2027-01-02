# frozen_string_literal: true

class CreatePublicComItemsAndAccounts < ActiveRecord::Migration[8.1]
  def change
    create_table :public_com_items, id: :uuid do |t|
      t.references :family, null: false, foreign_key: true, type: :uuid
      t.string :name, null: false

      t.string :institution_id
      t.string :institution_name
      t.string :institution_domain
      t.string :institution_url
      t.string :institution_color

      t.string :status, null: false, default: "good"
      t.boolean :scheduled_for_deletion, null: false, default: false
      t.boolean :pending_account_setup, null: false, default: false

      t.datetime :sync_start_date

      t.jsonb :raw_payload
      t.jsonb :raw_institution_payload

      # The personal secret key the user created in Public, and the short-lived
      # access token exchanged for it, kept until shortly before it expires.
      t.text :secret_key, null: false
      t.text :access_token
      t.datetime :access_token_expires_at

      t.timestamps
    end

    add_index :public_com_items, :status

    create_table :public_com_accounts, id: :uuid do |t|
      t.references :public_com_item, null: false, foreign_key: true, type: :uuid

      t.string :name
      t.string :account_id, null: false
      t.string :account_type
      t.string :currency

      t.decimal :current_balance, precision: 19, scale: 4
      t.decimal :cash_balance, precision: 19, scale: 4, default: 0.0

      t.jsonb :institution_metadata
      t.jsonb :raw_payload
      t.jsonb :raw_holdings_payload, default: []
      t.jsonb :raw_activities_payload, default: []
      t.datetime :last_holdings_sync
      t.datetime :last_activities_sync

      t.timestamps
    end

    # Unique per item: two connections can see the same provider account.
    add_index :public_com_accounts,
              [ :public_com_item_id, :account_id ],
              unique: true,
              name: "index_public_com_accounts_on_item_and_account_id"
  end
end
