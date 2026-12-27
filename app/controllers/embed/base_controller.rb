# frozen_string_literal: true

module Embed
  class BaseController < ActionController::Base
    AccessDenied = Class.new(StandardError)

    layout 'embed'

    skip_before_action :verify_authenticity_token
    before_action :set_cors_headers
    before_action :authenticate_embed_token!, except: %i[preflight]
    before_action :set_active_storage_url_options, except: %i[preflight]

    rescue_from AccessDenied do |e|
      render json: { error: e.message }, status: :forbidden
    end

    def preflight
      head :no_content
    end

    private

    def authenticate_embed_token!
      token = params[:token] || request.headers['X-Embed-Token']

      if token.blank?
        return render json: { error: 'Missing embed token' }, status: :unauthorized
      end

      payload = JsonWebToken.decode(token)

      @embed_user = User.joins(:access_token).active.find_by(access_token: { sha256: payload['token_hash'] })

      unless @embed_user
        return render json: { error: 'Invalid token' }, status: :unauthorized
      end

      @embed_account = @embed_user.account
      @embed_token_payload = payload
    rescue JWT::ExpiredSignature
      render json: { error: 'Token expired' }, status: :unauthorized
    rescue JWT::DecodeError => e
      render json: { error: "Invalid token: #{e.message}" }, status: :unauthorized
    end

    def embed_ability
      @embed_ability ||= Ability.new(@embed_user)
    end

    def authorize_embed!(action, subject)
      raise AccessDenied, 'Not authorized' unless embed_ability.can?(action, subject)
    end

    def token_scope
      @token_scope ||= @embed_token_payload.slice('template_id', 'submission_id').compact_blank
    end

    def enforce_unscoped_token!
      deny_token_scope! if token_scope.present?
    end

    def enforce_template_scope!(template)
      return if token_scope.blank?

      deny_token_scope! if token_scope['template_id'].to_i != template.id
    end

    # A template token also opens the submissions created from that template.
    def enforce_submission_scope!(submission)
      return if token_scope.blank?

      is_allowed =
        if token_scope['submission_id']
          token_scope['submission_id'].to_i == submission.id
        else
          token_scope['template_id'].to_i == submission.template_id
        end

      deny_token_scope! unless is_allowed
    end

    def deny_token_scope!
      raise AccessDenied, 'Token not authorized for this resource'
    end

    def set_cors_headers
      origin = request.headers['Origin']

      if origin.present?
        headers['Access-Control-Allow-Origin'] = origin
        headers['Access-Control-Allow-Credentials'] = 'true'
      else
        headers['Access-Control-Allow-Origin'] = '*'
      end

      headers['Access-Control-Allow-Methods'] = 'GET, POST, PUT, PATCH, OPTIONS'
      headers['Access-Control-Allow-Headers'] = 'Content-Type, X-Embed-Token'
      headers['Access-Control-Max-Age'] = '3600'
      headers.delete('X-Frame-Options')
      response.set_header('Content-Security-Policy', "frame-ancestors *")
    end

    def set_active_storage_url_options
      ActiveStorage::Current.url_options = { host: request.base_url }
    end
  end
end
