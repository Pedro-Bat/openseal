# frozen_string_literal: true

require 'bigdecimal'
require 'stripe'

module Submitters
  # Stripe Checkout sessions are bound to a submitter, a payment field and a price through the session metadata.
  # The metadata is written by the server only, so it is what a returned session is checked against.
  module StripePayments
    SESSION_ID_REGEXP = /\Acs_\w+\z/

    module_function

    def load_config(account)
      EncryptedConfig.find_by(account:, key: EncryptedConfig::STRIPE_KEY)&.value
    end

    def payment_fields(submitter)
      fields = submitter.submission.template_fields.presence || submitter.submission.template&.fields || []

      fields.select { |f| f['type'] == 'payment' && f['submitter_uuid'] == submitter.uuid }
    end

    def find_session_field(submitter, session)
      field_uuid = session_metadata(session)['field_uuid']

      return payment_fields(submitter).first if field_uuid.blank?

      payment_fields(submitter).find { |f| f['uuid'] == field_uuid }
    end

    def verify!(submitter, field, session_id, values: submitter.values)
      unless session_id.is_a?(String) && session_id.match?(SESSION_ID_REGEXP)
        raise SubmitValues::ValidationError, 'Payment not verified'
      end

      config = load_config(submitter.account)

      raise SubmitValues::ValidationError, 'Stripe is not configured' if config.blank?

      session = Stripe::Checkout::Session.retrieve(session_id, { api_key: config['secret_key'] })

      return true if valid_session?(session, submitter, field, values:)

      raise SubmitValues::ValidationError, 'Payment not verified'
    rescue Stripe::StripeError => e
      Rollbar.warning(e) if defined?(Rollbar)

      raise SubmitValues::ValidationError, 'Unable to verify payment, please try again'
    end

    def valid_session?(session, submitter, field, values: submitter.values)
      return false if field.blank?
      return false if session.payment_status != 'paid'

      metadata = session_metadata(session)

      return false if metadata['submitter_slug'] != submitter.slug
      # Sessions created before the field and the price were stored in the metadata carry only the submitter.
      return payment_fields(submitter).first == field if metadata['field_uuid'].blank?
      return false if metadata['field_uuid'] != field['uuid']

      covers_price?(metadata, price_metadata(field, values))
    end

    def checkout_metadata(submitter, field)
      {
        submitter_slug: submitter.slug,
        submission_id: submitter.submission_id,
        field_uuid: field['uuid'],
        **price_metadata(field, submitter.values)
      }
    end

    def price_metadata(field, values)
      preferences = field['preferences'] || {}
      price_ref = preferences['payment_link_id'].presence || preferences['price_id'].presence

      return { price_ref:, quantity: calculate_quantity(preferences, values) } if price_ref

      { currency: (preferences['currency'].presence || 'USD').downcase, amount: calculate_amount(preferences, values) }
    end

    def covers_price?(metadata, expected)
      return false if metadata['price_ref'].presence != expected[:price_ref]
      return false if metadata['currency'].presence != expected[:currency]

      metadata['amount'].to_i >= expected[:amount].to_i && metadata['quantity'].to_i >= expected[:quantity].to_i
    end

    def session_metadata(session)
      (session.metadata&.to_hash || {}).to_h { |key, value| [key.to_s, value] }
    end

    def calculate_amount(preferences, values)
      (calculate_price(preferences, values).to_f * 100).round
    end

    def calculate_price(preferences, values)
      if preferences['formula'].present?
        formula = preferences['formula'].gsub(/\{\{(.*?)\}\}/) do
          values&.dig(::Regexp.last_match(1)) || 0.0
        end
        # Evaluate simple arithmetic only (safe: no eval)
        safe_eval_formula(formula)
      else
        preferences['price'].to_f
      end
    end

    def calculate_quantity(preferences, values)
      if preferences['formula'].present?
        quantity = calculate_price(preferences, values).to_i
        [quantity, 1].max
      else
        1
      end
    end

    def safe_eval_formula(formula)
      sanitized = formula.to_s.strip
      allowed = /\A[\d\s\+\-\*\/\.\(\)]+\z/
      return 0 unless sanitized.match?(allowed)

      tokens = sanitized.scan(/\d+\.?\d*|[+\-*\/()]/)
      pos = [0]
      result = parse_expression(tokens, pos)
      result.to_f.round(2)
    rescue StandardError
      0
    end

    def parse_expression(tokens, pos)
      left = parse_term(tokens, pos)

      while pos[0] < tokens.length && ['+', '-'].include?(tokens[pos[0]])
        op = tokens[pos[0]]
        pos[0] += 1
        right = parse_term(tokens, pos)
        left = op == '+' ? left + right : left - right
      end

      left
    end

    def parse_term(tokens, pos)
      left = parse_factor(tokens, pos)

      while pos[0] < tokens.length && ['*', '/'].include?(tokens[pos[0]])
        op = tokens[pos[0]]
        pos[0] += 1
        right = parse_factor(tokens, pos)
        left = op == '*' ? left * right : (right.zero? ? BigDecimal('0') : left / right)
      end

      left
    end

    def parse_factor(tokens, pos)
      return BigDecimal('0') if pos[0] >= tokens.length

      token = tokens[pos[0]]

      if token == '('
        pos[0] += 1
        result = parse_expression(tokens, pos)
        pos[0] += 1 if pos[0] < tokens.length && tokens[pos[0]] == ')'
        result
      else
        pos[0] += 1
        BigDecimal(token)
      end
    end
  end
end
