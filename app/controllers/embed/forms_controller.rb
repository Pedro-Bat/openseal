# frozen_string_literal: true

module Embed
  class FormsController < BaseController
    around_action :with_browser_locale
    skip_before_action :authenticate_embed_token!, only: %i[update]
    before_action :load_submitter_for_update, only: %i[update]

    def show
      @submitter = find_submitter

      return render json: { error: 'Submitter not found' }, status: :not_found unless @submitter

      submission = @submitter.submission

      return render :completed if @submitter.completed_at?
      return render :locked if locked?(@submitter)

      unless Submitters::AuthorizedForForm.call(@submitter, nil, request)
        return render :verification_required
      end

      Submissions.preload_with_pages(submission)

      @form_configs = Submitters::FormConfigs.call(@submitter, [])
      @attachments_index = build_attachments_index(submission)
    end

    def update
      unless Submitters::AuthorizedForForm.call(@submitter, nil, request)
        return render json: { error: I18n.t('verification_required_refresh_the_page_and_pass_2fa') },
                      status: :unprocessable_content
      end

      if @submitter.completed_at?
        return render json: { error: 'Form has been completed already' }, status: :unprocessable_content
      end

      if @submitter.submission.template&.archived_at? || @submitter.submission.archived_at?
        return render json: { error: 'Form has been archived' }, status: :unprocessable_content
      end

      if @submitter.submission.expired?
        return render json: { error: 'Form has been expired' }, status: :unprocessable_content
      end

      if @submitter.declined_at?
        return render json: { error: 'Form has been declined' }, status: :unprocessable_content
      end

      if @submitter.viewer?
        return render json: { error: 'Form is view only' }, status: :unprocessable_content
      end

      Submitters::SubmitValues.call(@submitter, params, request)

      head :ok
    rescue Submitters::SubmitValues::RequiredFieldError => e
      render json: { field_uuid: e.message }, status: :unprocessable_content
    rescue Submitters::SubmitValues::ValidationError => e
      render json: { error: e.message }, status: :unprocessable_content
    end

    def completed
      @submitter = find_submitter

      return render json: { error: 'Submitter not found' }, status: :not_found unless @submitter
    end

    private

    def find_submitter
      if params[:submission_id]
        submission = @embed_account.submissions.find(params[:submission_id])
        authorize_submission!(submission)
        submission.submitters.find_by(email: params[:email]) || submission.submitters.first
      elsif params[:slug]
        Submitter.find_by!(slug: params[:slug]).tap do |submitter|
          raise ActiveRecord::RecordNotFound unless submitter.submission.account_id == @embed_account.id

          authorize_submission!(submitter.submission)
        end
      end
    end

    def authorize_submission!(submission)
      enforce_submission_scope!(submission)
      authorize_embed!(:read, submission)
    end

    def locked?(submitter)
      submission = submitter.submission

      submission.template&.archived_at? || submission.archived_at? || submission.expired? || submitter.declined_at?
    end

    def load_submitter_for_update
      @submitter = Submitter.find_by!(slug: params[:slug])
    end

    def build_attachments_index(submission)
      ActiveStorage::Attachment
        .where(record: submission.submitters)
        .preload(:blob)
        .index_by(&:uuid)
    end

    def with_browser_locale(&)
      account_locale = @embed_account&.locale if respond_to?(:authenticate_embed_token!, true)
      locale = account_locale || I18n.default_locale

      locale = locale.to_s.split('-').first if !I18n.available_locales.map(&:to_s).include?(locale.to_s)

      I18n.with_locale(locale, &)
    end
  end
end
