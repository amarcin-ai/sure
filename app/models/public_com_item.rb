# frozen_string_literal: true

# A family's connection to Public, authorised by a personal secret key.
# ProviderItem supplies syncing (through PublicComItem::Syncer, which calls
# #import_latest_public_com_data, #process_accounts and #schedule_account_syncs)
# and unlinking. The item also caches the short-lived access token Public issues
# for the key, so each sync does not exchange the key again.
class PublicComItem < ProviderItem
  include Provided, Encryptable, DestroyableLater, ProviderDisconnectable

  # Set to true once this provider implements removal of the data it imported, so
  # a client may disconnect with disposition "discard". Left false until then:
  # the capability is advertised to API clients, and claiming it without the
  # implementation would tell a family their data was deleted when it was not.
  # ProviderItem::Unlinking#unlink_all! always retains; see Financekit::Purge for
  # the worked example of a discard.
  self.supports_discard = false

  enum :status, { good: "good", requires_update: "requires_update" }, default: :good

  if encryption_ready?
    encrypts :secret_key, deterministic: true
    encrypts :access_token
    encrypts :raw_payload
    encrypts :raw_institution_payload
  end

  validates :name, presence: true
  validates :secret_key, presence: true, on: :create
  validate :secret_key_cannot_be_blank_when_changed
  before_validation :normalize_secret_key
  # A token issued for the previous key must not outlive it.
  before_save :clear_access_token, if: :will_save_change_to_secret_key?

  belongs_to :family
  has_one_attached :logo, dependent: :purge_later

  has_many :public_com_accounts, dependent: :destroy
  has_many :accounts, through: :public_com_accounts

  scope :active, -> { where(scheduled_for_deletion: false) }
  # Family::Syncer discovers provider items reflectively and calls `syncable` on every
  # `*_items` association whose model includes Syncable. Omitting this scope breaks the
  # whole nightly family sync, not just this provider.
  scope :syncable, -> { active }
  scope :ordered, -> { order(created_at: :desc) }
  scope :needs_update, -> { where(status: :requires_update) }
  scope :with_credentials, -> { where.not(secret_key: [ nil, *BLANK_TOKEN_SENTINELS ]).where("BTRIM(secret_key) <> ''") }

  def self.resolve_for(family:, public_com_item_id: nil)
    normalized_id = public_com_item_id.to_s.strip.presence

    if normalized_id.present?
      return family.public_com_items.active.with_credentials.find_by(id: normalized_id)
    end

    credentialed_items = family.public_com_items.active.with_credentials.ordered
    credentialed_items.first if credentialed_items.one?
  end

  def import_latest_public_com_data(sync_start_date: nil)
    provider = public_com_provider
    unless provider
      Rails.logger.error "PublicComItem #{id} - Cannot import: provider is not configured"
      raise Provider::PublicCom::PublicComError.new("Public provider is not configured", :not_configured)
    end

    PublicComItem::Importer.new(self, public_com_provider: provider, sync_start_date: sync_start_date).import
  rescue => e
    Rails.logger.error "PublicComItem #{id} - Failed to import data: #{e.class}"
    raise
  end

  def process_accounts
    return [] if public_com_accounts.empty?

    results = []
    public_com_accounts.joins(:account).includes(:account).merge(Account.visible).each do |public_com_account|
      begin
        result = PublicComAccount::Processor.new(public_com_account).process
        results << { public_com_account_id: public_com_account.id, success: true, result: result }
      rescue => e
        Rails.logger.error "PublicComItem #{id} - Failed to process account #{public_com_account.id}: #{e.message}"
        capture_processing_failure(public_com_account, e)
        results << { public_com_account_id: public_com_account.id, success: false, error: e.message }
      end
    end

    results
  end

  def schedule_account_syncs(parent_sync: nil, window_start_date: nil, window_end_date: nil)
    return [] if accounts.empty?

    results = []
    accounts.visible.each do |account|
      begin
        account.sync_later(
          parent_sync: parent_sync,
          window_start_date: window_start_date,
          window_end_date: window_end_date
        )
        results << { account_id: account.id, success: true }
      rescue => e
        Rails.logger.error "PublicComItem #{id} - Failed to schedule sync for account #{account.id}: #{e.message}"
        results << { account_id: account.id, success: false, error: e.message }
      end
    end

    results
  end

  def upsert_public_com_snapshot!(accounts_snapshot)
    update!(raw_payload: accounts_snapshot)
  end

  def has_completed_initial_setup?
    accounts.any?
  end

  def credentials_update_required?
    requires_update?
  end

  def sync_status_summary
    total_accounts = total_accounts_count
    linked_count = linked_accounts_count
    unlinked_count = unlinked_accounts_count

    if total_accounts == 0
      I18n.t("public_com_items.sync_status.no_accounts")
    elsif unlinked_count == 0
      I18n.t("public_com_items.sync_status.synced", count: linked_count)
    else
      I18n.t("public_com_items.sync_status.synced_with_setup", linked: linked_count, unlinked: unlinked_count)
    end
  end

  def linked_accounts_count
    public_com_accounts.joins(:account_provider).count
  end

  def unlinked_accounts_count
    public_com_accounts.left_joins(:account_provider).where(account_providers: { id: nil }).count
  end

  def total_accounts_count
    public_com_accounts.count
  end

  def institution_display_name
    institution_name.presence || institution_domain.presence || name
  end

  def connected_institutions
    public_com_accounts.where.not(institution_metadata: nil)
                       .pluck(:institution_metadata)
                       .compact
                       .uniq { |inst| inst["name"] || inst["institution_name"] }
  end

  def institution_summary
    institutions = connected_institutions
    case institutions.count
    when 0
      I18n.t("public_com_items.institution_summary.none")
    when 1
      I18n.t("public_com_items.institution_summary.one", name: institutions.first["name"])
    else
      I18n.t("public_com_items.institution_summary.count", count: institutions.count)
    end
  end

  def credentials_configured?
    secret_key.to_s.strip.present?
  end

  # Token store for Provider::PublicCom: the cached access token while it has
  # more than the refresh margin left, otherwise nil.
  def cached_access_token
    return nil if access_token.blank? || access_token_expires_at.blank?
    return nil if access_token_expires_at <= Time.current + Provider::PublicCom::ACCESS_TOKEN_REFRESH_MARGIN

    access_token
  end

  def store_access_token!(token, expires_at)
    update!(access_token: token, access_token_expires_at: expires_at)
  end

  private

    def capture_processing_failure(public_com_account, error)
      DebugLogEntry.capture(
        category: "provider_sync_error",
        level: "error",
        message: "Failed to process account",
        source: self.class.name,
        provider_key: "public_com",
        family: family,
        account_provider: public_com_account.account_provider,
        metadata: {
          public_com_item_id: id,
          public_com_account_id: public_com_account.id,
          error_class: error.class.name,
          error_message: error.message.lines.first&.chomp
        }
      )
    end

    def normalize_secret_key
      self.secret_key = secret_key&.strip
    end

    def secret_key_cannot_be_blank_when_changed
      return unless persisted? && will_save_change_to_secret_key? && secret_key.blank?

      errors.add(:secret_key, :blank)
    end

    def clear_access_token
      self.access_token = nil
      self.access_token_expires_at = nil
    end
end
