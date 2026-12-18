# frozen_string_literal: true

module AccountBranding
  RASTER_CONTENT_TYPES = %w[image/png image/jpeg image/jpg].freeze

  module_function

  # Returns the account whose uploaded company logo should replace the default
  # product logo. On single-tenant (self-hosted) installs it falls back to the
  # first account with a logo, so public pages (login, signing, etc.) are branded too.
  def logo_account(account = nil)
    return account if account&.company_logo&.attached?
    return if Docuseal.multitenant?

    Account.joins(:company_logo_attachment).order(:id).first
  end

  def raster_logo?(account)
    account&.company_logo&.attached? && account.company_logo.content_type.in?(RASTER_CONTENT_TYPES)
  end
end
