# frozen_string_literal: true

module PublicComAccount::DataHelpers
  extend ActiveSupport::Concern

  # Instrument types whose symbol a securities provider can price as a listed share.
  LISTED_INSTRUMENT_TYPES = %w[EQUITY INDEX].freeze
  CRYPTO_INSTRUMENT_TYPE = "CRYPTO"

  private

    # Public sends amounts and quantities as decimal strings.
    def parse_decimal(value)
      return nil if value.blank?

      BigDecimal(value.to_s.strip)
    rescue ArgumentError, TypeError
      nil
    end

    # Public's timestamps are UTC; the date is the one in the family's time zone.
    def parse_date(value, family: nil)
      return nil if value.blank?

      time = Time.zone.parse(value.to_s)
      return nil if time.nil?

      timezone = family&.timezone.presence
      (timezone ? time.in_time_zone(timezone) : time).to_date
    rescue ArgumentError, TypeError
      nil
    end

    # Shares are resolved through the securities providers so they get prices.
    # Options, bonds and other instruments Public trades have symbols no price
    # provider quotes, so they become offline securities valued from Public's data.
    def resolve_security(symbol, instrument_type, name = nil)
      symbol = symbol.to_s.strip.upcase
      return nil if symbol.blank?

      type = instrument_type.to_s.upcase
      security = case type
      when CRYPTO_INSTRUMENT_TYPE
        Security::Resolver.new("CRYPTO:#{symbol}").resolve
      when *LISTED_INSTRUMENT_TYPES
        Security::Resolver.new(symbol).resolve
      end
      security ||= offline_security(type == CRYPTO_INSTRUMENT_TYPE ? "CRYPTO:#{symbol}" : symbol)

      security.update!(name: name) if name.present? && security.name.blank?
      security
    end

    def offline_security(ticker)
      Security.find_or_initialize_by_ticker_and_exchange(ticker: ticker).tap do |security|
        security.offline = true if security.new_record?
        security.save! if security.changed?
      end
    rescue ActiveRecord::RecordNotUnique
      Security.find_by_ticker_and_exchange(ticker: ticker)
    end
end
