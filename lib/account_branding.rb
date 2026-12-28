# frozen_string_literal: true

module AccountBranding
  RASTER_CONTENT_TYPES = %w[image/png image/jpeg image/jpg].freeze

  # LICENSE_ADDITIONAL_TERMS (AGPLv3 section 7(b)) requires keeping the original
  # DocuSeal attribution in interactive user interfaces.
  UPSTREAM_NAME = 'DocuSeal'
  UPSTREAM_URL = 'https://github.com/docusealco/docuseal'

  module_function

  # Returns the account whose uploaded company logo should replace the default
  # product logo. On single-tenant (self-hosted) installs it falls back to the
  # first account with a logo, so public pages (login, signing, etc.) are branded too.
  def logo_account(account = nil)
    return account if account&.company_logo&.attached?
    return if Docuseal.multitenant?

    Account.joins(:company_logo_attachment).order(:id).first
  end

  # Name shown in place of the product name (browser tab title, navbar, signing pages).
  # Configured in Settings -> Personalization; falls back to the product name.
  def app_name(account = nil)
    account ||= Account.order(:id).first unless Docuseal.multitenant?

    return Docuseal.product_name unless account

    value = AccountConfigs.find_for_account(account, AccountConfig::APP_NAME_KEY)&.value

    value.is_a?(String) && value.strip.present? ? value.strip : Docuseal.product_name
  end

  def custom_app_name?(account = nil)
    app_name(account) != Docuseal.product_name
  end

  def raster_logo?(account)
    account&.company_logo&.attached? && account.company_logo.content_type.in?(RASTER_CONTENT_TYPES)
  end
end
