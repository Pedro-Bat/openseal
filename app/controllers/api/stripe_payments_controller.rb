# frozen_string_literal: true

module Api
  class StripePaymentsController < ApiBaseController
    skip_before_action :authenticate_user!
    skip_authorization_check

    def create
      submitter = Submitter.find_by!(slug: params[:submitter_slug])
      field = find_payment_field(submitter, params[:field_uuid])
      @stripe_config = load_stripe_config(submitter.account)

      return render json: { message: 'Stripe is not configured' }, status: :unprocessable_content unless @stripe_config

      require 'stripe'

      if params[:check_status]
        return handle_status_check(submitter, field)
      end

      session = create_checkout_session(submitter, field, params[:referer])

      render json: { url: session.url }
    rescue Stripe::StripeError => e
      render json: { message: e.message }, status: :unprocessable_content
    end

    def update
      submitter = Submitter.find_by!(slug: params[:submitter_slug])
      @stripe_config = load_stripe_config(submitter.account)

      return render json: { error: 'Stripe is not configured' }, status: :unprocessable_content unless @stripe_config

      require 'stripe'

      session = Stripe::Checkout::Session.retrieve(params[:id], stripe_opts)

      if session.payment_status != 'paid'
        return render json: { error: "Payment not completed (status: #{session.payment_status})" },
                      status: :unprocessable_content
      end

      field = Submitters::StripePayments.find_session_field(submitter, session)

      if Submitters::StripePayments.valid_session?(session, submitter, field)
        render json: { uuid: session.id, status: 'paid' }
      else
        render json: { error: 'Payment not verified' }, status: :unprocessable_content
      end
    rescue Stripe::StripeError => e
      render json: { error: e.message }, status: :unprocessable_content
    end

    private

    def stripe_opts
      { api_key: @stripe_config['secret_key'] }
    end

    def find_payment_field(submitter, field_uuid)
      Submitters::StripePayments.payment_fields(submitter).find { |f| f['uuid'] == field_uuid } ||
        (raise ActiveRecord::RecordNotFound, 'Payment field not found')
    end

    def load_stripe_config(account)
      Submitters::StripePayments.load_config(account)
    end

    def handle_status_check(submitter, field)
      render json: { url: nil }
    end

    def create_checkout_session(submitter, field, referer)
      preferences = field['preferences'] || {}
      success_url = build_success_url(referer)
      cancel_url = referer || submitter_url(submitter)

      if preferences['payment_link_id'].present?
        create_payment_link_session(preferences, submitter, field, success_url, cancel_url)
      elsif preferences['price_id'].present?
        create_price_id_session(preferences, submitter, field, success_url, cancel_url)
      else
        create_one_off_session(preferences, submitter, field, success_url, cancel_url)
      end
    end

    def create_payment_link_session(preferences, submitter, field, success_url, cancel_url)
      payment_link = Stripe::PaymentLink.retrieve(preferences['payment_link_id'], stripe_opts)
      line_items = payment_link.line_items.data.map do |item|
        quantity = Submitters::StripePayments.calculate_quantity(preferences, submitter.values)
        { price: item.price.id, quantity: }
      end

      Stripe::Checkout::Session.create({
        line_items:,
        mode: 'payment',
        success_url:,
        cancel_url:,
        customer_email: submitter.email,
        metadata: Submitters::StripePayments.checkout_metadata(submitter, field)
      }, stripe_opts)
    end

    def create_price_id_session(preferences, submitter, field, success_url, cancel_url)
      quantity = Submitters::StripePayments.calculate_quantity(preferences, submitter.values)

      Stripe::Checkout::Session.create({
        line_items: [{ price: preferences['price_id'], quantity: }],
        mode: 'subscription',
        success_url:,
        cancel_url:,
        customer_email: submitter.email,
        metadata: Submitters::StripePayments.checkout_metadata(submitter, field)
      }, stripe_opts)
    end

    def create_one_off_session(preferences, submitter, field, success_url, cancel_url)
      currency = (preferences['currency'] || 'USD').downcase
      amount = Submitters::StripePayments.calculate_amount(preferences, submitter.values)

      return Struct.new(:url).new(nil) if amount <= 0

      Stripe::Checkout::Session.create({
        line_items: [{
          price_data: {
            currency:,
            product_data: { name: field['name'].presence || 'Payment' },
            unit_amount: amount
          },
          quantity: 1
        }],
        mode: 'payment',
        success_url:,
        cancel_url:,
        customer_email: submitter.email,
        metadata: Submitters::StripePayments.checkout_metadata(submitter, field)
      }, stripe_opts)
    end

    def build_success_url(referer)
      return referer if referer.blank?

      separator = referer.include?('?') ? '&' : '?'
      "#{referer}#{separator}stripe_session_id={CHECKOUT_SESSION_ID}"
    end

    def submitter_url(submitter)
      Rails.application.routes.url_helpers.submit_form_url(slug: submitter.slug, host: request.host)
    end
  end
end
