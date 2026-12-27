# frozen_string_literal: true

describe 'Embed' do
  let(:account) { create(:account) }
  let(:author) { create(:user, account:) }
  let(:template) { create(:template, account:, author:, only_field_types: %w[text]) }
  let(:other_template) { create(:template, account:, author:, only_field_types: %w[text]) }
  let(:submission) { create(:submission, :with_submitters, template:, created_by_user: author) }
  let(:other_submission) { create(:submission, :with_submitters, template: other_template, created_by_user: author) }
  let(:submitter) { submission.submitters.first }

  def embed_token(user = author, **params)
    post '/api/embed_tokens', headers: { 'x-auth-token': user.access_token.token }, params: params.to_json,
                              env: { 'CONTENT_TYPE' => 'application/json' }

    response.parsed_body['token']
  end

  describe 'POST /api/embed_tokens' do
    it 'returns 401 without an API key' do
      post '/api/embed_tokens'

      expect(response).to have_http_status(:unauthorized)
    end

    it 'returns 401 for a browser session without an API key' do
      sign_in(author)
      post '/api/embed_tokens'

      expect(response).to have_http_status(:unauthorized)
    end

    it 'does not issue a token for a template of another account' do
      other_user = create(:user, account: create(:account))
      other_account_template = create(:template, account: other_user.account, author: other_user)

      expect { embed_token(template_id: other_account_template.id) }.to raise_error(ActiveRecord::RecordNotFound)
    end

    it 'limits the expiration to 24 hours' do
      payload = JsonWebToken.decode(embed_token(expire_in: 10.days.to_i))

      expect(payload['exp']).to be_within(5).of(24.hours.from_now.to_i)
    end
  end

  describe 'builder' do
    let(:params) { { template: { name: 'Renamed' } } }

    it 'opens and updates the template of the token' do
      token = embed_token(template_id: template.id)

      get '/embed/builder', params: { token:, template_id: template.id }
      expect(response).to have_http_status(:ok)

      put "/embed/builder?template_id=#{template.id}", params:, headers: { 'X-Embed-Token' => token }
      expect(response).to have_http_status(:ok)
      expect(template.reload.name).to eq('Renamed')

      get '/embed/builder/documents_index', params: { token:, template_id: template.id }
      expect(response).to have_http_status(:ok)
    end

    it 'does not open another template' do
      token = embed_token(template_id: template.id)

      put "/embed/builder?template_id=#{other_template.id}", params:, headers: { 'X-Embed-Token' => token }

      expect(response).to have_http_status(:forbidden)
      expect(other_template.reload.name).not_to eq('Renamed')
    end

    it 'does not open a template with a submission token' do
      get '/embed/builder', params: { token: embed_token(submission_id: submission.id), template_id: template.id }

      expect(response).to have_http_status(:forbidden)
    end

    it 'creates templates and custom fields only with an unscoped token' do
      headers = { 'X-Embed-Token' => embed_token(template_id: template.id) }

      expect { post '/embed/builder', params: { name: 'New' }, headers: }.not_to change(Template, :count)
      expect(response).to have_http_status(:forbidden)

      post('/embed/builder/custom_fields', params: { value: [{ name: 'A' }] }, headers:)
      expect(response).to have_http_status(:forbidden)

      headers = { 'X-Embed-Token' => embed_token }

      expect { post '/embed/builder', params: { name: 'New' }, headers: }.to change(Template, :count).by(1)

      post('/embed/builder/custom_fields', params: { value: [{ name: 'A' }] }, headers:)
      expect(response).to have_http_status(:ok)
    end

    it 'allows editors and denies viewers' do
      { User::EDITOR_ROLE => :ok, User::VIEWER_ROLE => :forbidden }.each do |role, status|
        token = embed_token(create(:user, account:, role:))

        put "/embed/builder?template_id=#{template.id}", params:, headers: { 'X-Embed-Token' => token }
        expect(response).to have_http_status(status)
      end
    end
  end

  describe 'form' do
    it 'opens the form with a submission, template or unscoped token' do
      [{ submission_id: submission.id }, { template_id: template.id }, {}].each do |scope|
        token = embed_token(**scope)

        get '/embed/form', params: { token:, submission_id: submission.id, email: submitter.email }
        expect(response).to have_http_status(:ok)
        expect(response.body).to include('submission-form')

        get '/embed/form', params: { token:, slug: submitter.slug }
        expect(response).to have_http_status(:ok)
      end
    end

    it 'does not open a submission out of the token scope' do
      [{ submission_id: other_submission.id }, { template_id: other_template.id }].each do |scope|
        token = embed_token(**scope)

        get '/embed/form', params: { token:, submission_id: submission.id }
        expect(response).to have_http_status(:forbidden)

        get '/embed/form', params: { token:, slug: submitter.slug }
        expect(response).to have_http_status(:forbidden)
      end
    end

    it 'does not show the document when it is declined or requires verification' do
      token = embed_token

      submitter.update!(declined_at: Time.current)
      get '/embed/form', params: { token:, slug: submitter.slug }
      expect(response.body).not_to include('<submission-form')

      submitter.update!(declined_at: nil, preferences: { 'require_email_2fa' => true })
      get '/embed/form', params: { token:, slug: submitter.slug }
      expect(response.body).not_to include('<submission-form')
      expect(response.body).to include("/s/#{submitter.slug}")
    end

    it 'completes the form' do
      put "/embed/form/#{submitter.slug}", params: { completed: 'true', values: text_values }

      expect(response).to have_http_status(:ok)
      expect(submitter.reload).to be_completed_at
    end

    it 'applies the checks of the signing page' do
      [{ preferences: { 'require_email_2fa' => true } }, { declined_at: Time.current }].each do |attrs|
        submitter.update!(preferences: {}, declined_at: nil, **attrs)

        put "/embed/form/#{submitter.slug}", params: { completed: 'true', values: text_values }

        expect(response).to have_http_status(:unprocessable_content)
        expect(submitter.reload).not_to be_completed_at
      end
    end

    it 'accepts a verified two factor token' do
      submitter.update!(preferences: { 'require_email_2fa' => true })

      two_factor_token = Submitter.signed_id_verifier.generate(submitter.slug, purpose: :email_two_factor)

      put "/embed/form/#{submitter.slug}", params: { completed: 'true', values: text_values, two_factor_token: }

      expect(response).to have_http_status(:ok)
    end

    def text_values
      submission.template_fields.to_h { |f| [f['uuid'], 'Text'] }
    end
  end
end
