# frozen_string_literal: true

module Api
  class EmbedTokensController < ApiBaseController
    MAX_EXPIRE_IN = 24.hours.to_i
    DEFAULT_EXPIRE_IN = 1.hour.to_i

    skip_authorization_check

    def create
      return render json: { error: 'Not authenticated' }, status: :unauthorized unless token_user

      expires_at = expire_in.seconds.from_now

      payload = { token_hash:, exp: expires_at.to_i, **token_scope }

      render json: { token: JsonWebToken.encode(payload), expires_at: Time.at(payload[:exp]).iso8601 }
    end

    private

    def expire_in
      value = [(params[:expire_in] || DEFAULT_EXPIRE_IN).to_i, MAX_EXPIRE_IN].min

      value.positive? ? value : DEFAULT_EXPIRE_IN
    end

    def token_hash
      @token_hash ||= Digest::SHA256.hexdigest(request.headers['X-Auth-Token'].to_s)
    end

    # The embed token always acts as the owner of the API key, even when a browser session is present.
    def token_user
      @token_user ||= User.joins(:access_token).active.find_by(access_token: { sha256: token_hash })
    end

    def token_scope
      scope = {}

      if params[:template_id].present?
        scope[:template_id] = find_readable(token_user.account.templates, params[:template_id])
      end

      if params[:submission_id].present?
        scope[:submission_id] = find_readable(token_user.account.submissions, params[:submission_id])
      end

      scope
    end

    def find_readable(relation, id)
      record = relation.find(id)

      Ability.new(token_user).authorize!(:read, record)

      record.id
    end
  end
end
