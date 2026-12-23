# frozen_string_literal: true

module BrandingHelper
  # Custom app name from Settings -> Personalization, or the product name.
  # Works in views of controllers that don't inherit ApplicationController too.
  def app_display_name
    @app_display_name ||=
      if controller.respond_to?(:branding_app_name, true)
        controller.send(:branding_app_name)
      else
        AccountBranding.app_name
      end
  end
end
