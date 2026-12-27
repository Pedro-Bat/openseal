# frozen_string_literal: true

describe 'Stripe payments' do
  let(:account) { create(:account) }
  let(:author) { create(:user, account:) }
  let(:template) { create(:template, account:, author:, only_field_types: %w[number payment]) }
  let(:submission) { create(:submission, :with_submitters, template:, created_by_user: author) }
  let(:submitter) { submission.submitters.first }
  let(:payment_field) { submission.template_fields.find { |f| f['type'] == 'payment' } }
  let(:number_field) { submission.template_fields.find { |f| f['type'] == 'number' } }
  let(:session_id) { 'cs_test_123' }
  let(:metadata) do
    { submitter_slug: submitter.slug, submission_id: submission.id.to_s, field_uuid: payment_field['uuid'],
      currency: 'usd', amount: '5000' }
  end

  before do
    EncryptedConfig.create!(account:, key: EncryptedConfig::STRIPE_KEY,
                            value: { 'secret_key' => 'sk_test_1', 'webhook_secret' => 'whsec_1' })

    payment_field['preferences'] = { 'currency' => 'USD', 'formula' => "{{#{number_field['uuid']}}} * 25" }
    payment_field['required'] = true
    submission.save!
    submitter.update!(values: { number_field['uuid'] => 2 })
  end

  def stub_session(id: session_id, payment_status: 'paid', metadata: self.metadata)
    stub_request(:get, "https://api.stripe.com/v1/checkout/sessions/#{id}")
      .to_return(status: 200, body: session_body(id:, payment_status:, metadata:).to_json)
  end

  def session_body(id: session_id, payment_status: 'paid', metadata: self.metadata)
    { id:, object: 'checkout.session', payment_status:, metadata: }
  end

  def submit(value = session_id, **values)
    put "/s/#{submitter.slug}", params: { completed: 'true', values: { payment_field['uuid'] => value, **values } }
  end

  it 'stores the submitter, field and price in the checkout session' do
    checkout = stub_request(:post, 'https://api.stripe.com/v1/checkout/sessions')
               .with(body: hash_including('metadata' => metadata.transform_keys(&:to_s)))
               .to_return(status: 200, body: { id: session_id, url: 'https://checkout.stripe.com/1' }.to_json)

    post '/api/stripe_payments', params: { submitter_slug: submitter.slug, field_uuid: payment_field['uuid'],
                                           referer: 'http://example.com/s/1' }, as: :json

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['url']).to eq('https://checkout.stripe.com/1')
    expect(checkout).to have_been_requested
  end

  it 'completes the form with a paid session' do
    stub_session

    put "/api/stripe_payments/#{session_id}", params: { submitter_slug: submitter.slug }, as: :json
    expect(response.parsed_body).to eq('uuid' => session_id, 'status' => 'paid')

    submit
    expect(response).to have_http_status(:ok)
    expect(submitter.reload).to be_completed_at
    expect(submitter.values[payment_field['uuid']]).to eq(session_id)
  end

  it 'accepts a session created before the field was stored in the metadata' do
    stub_session(metadata: metadata.slice(:submitter_slug, :submission_id))

    submit
    expect(response).to have_http_status(:ok)
  end

  it 'does not accept a value which is not a session' do
    submit('paid')

    expect(response).to have_http_status(:unprocessable_content)
    expect(submitter.reload).not_to be_completed_at
    expect(submitter.values).not_to have_key(payment_field['uuid'])
  end

  it 'does not accept a session which is unpaid or belongs to something else' do
    [{ payment_status: 'unpaid' },
     { metadata: {} },
     { metadata: metadata.merge(submitter_slug: 'other') },
     { metadata: metadata.merge(field_uuid: SecureRandom.uuid) },
     { metadata: metadata.merge(currency: 'jpy') },
     { metadata: metadata.merge(amount: '4999') }].each do |attrs|
      WebMock.reset!
      stub_session(**attrs)

      put "/api/stripe_payments/#{session_id}", params: { submitter_slug: submitter.slug }, as: :json
      expect(response).to have_http_status(:unprocessable_content)

      submit
      expect(response).to have_http_status(:unprocessable_content)
      expect(submitter.reload).not_to be_completed_at
    end
  end

  it 'does not complete the form when the price was raised after the payment' do
    stub_session

    put "/s/#{submitter.slug}", params: { values: { payment_field['uuid'] => session_id } }
    expect(response).to have_http_status(:ok)

    put "/s/#{submitter.slug}", params: { values: { number_field['uuid'] => '10' } }
    expect(response).to have_http_status(:ok)

    put "/s/#{submitter.slug}", params: { completed: 'true' }
    expect(response).to have_http_status(:unprocessable_content)
    expect(submitter.reload).not_to be_completed_at
  end

  it 'does not complete the form when Stripe is unavailable' do
    stub_request(:get, "https://api.stripe.com/v1/checkout/sessions/#{session_id}").to_return(status: 500, body: '{}')

    submit
    expect(response).to have_http_status(:unprocessable_content)
  end

  it 'does not accept a payment as a prefilled API value' do
    put "/api/submitters/#{submitter.id}", headers: { 'x-auth-token': author.access_token.token },
                                           params: { values: { payment_field['uuid'] => 'paid' } }, as: :json

    expect(response).to have_http_status(:ok)
    expect(submitter.reload.values).not_to have_key(payment_field['uuid'])
  end

  describe 'webhook' do
    def post_webhook(metadata: self.metadata, secret: 'whsec_1')
      payload = { id: 'evt_1', object: 'event', type: 'checkout.session.completed',
                  data: { object: session_body(metadata:) } }.to_json
      timestamp = Time.current
      signature = Stripe::Webhook::Signature.compute_signature(timestamp, payload, secret)

      post '/api/stripe_webhooks', params: payload, headers: {
        'Content-Type' => 'application/json',
        'Stripe-Signature' => Stripe::Webhook::Signature.generate_header(timestamp, signature)
      }
    end

    it 'stores the payment' do
      post_webhook

      expect(response).to have_http_status(:ok)
      expect(submitter.reload.values[payment_field['uuid']]).to eq(session_id)
    end

    it 'ignores sessions without a submitter' do
      post_webhook(metadata: {})

      expect(response).to have_http_status(:ok)
    end

    it 'ignores events signed by another account' do
      EncryptedConfig.create!(account: create(:account), key: EncryptedConfig::STRIPE_KEY,
                              value: { 'secret_key' => 'sk_test_2', 'webhook_secret' => 'whsec_2' })

      post_webhook(secret: 'whsec_2')

      expect(response).to have_http_status(:ok)
      expect(submitter.reload.values).not_to have_key(payment_field['uuid'])
    end
  end
end
