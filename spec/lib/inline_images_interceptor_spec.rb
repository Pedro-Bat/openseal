# frozen_string_literal: true

RSpec.describe InlineImagesInterceptor do
  let(:png) { "\x89PNG\r\n\x1A\n\x00binary\xFF".b }
  let(:data_uri) { "data:image/png;base64,#{[png].pack('m0')}" }

  def deliver(html, attachment: nil)
    message = Mail.new(from: 'from@example.com', to: 'to@example.com', subject: 'Test')

    if attachment
      message.html_part = Mail::Part.new do
        content_type 'text/html; charset=UTF-8'
        body html
      end
      message.attachments['document.pdf'] = attachment
    else
      message.content_type = 'text/html; charset=UTF-8'
      message.body = html
    end

    HtmlToPlainTextInterceptor.delivering_email(message)
    described_class.delivering_email(message)

    Mail.new(message.encoded)
  end

  def inline_image(mail)
    mail.all_parts.find { |part| part.mime_type == 'image/png' }
  end

  it 'replaces embedded images with inline attachments' do
    mail = deliver(%(<html><body><p>Olá</p><img src="#{data_uri}" alt="Logo"></body></html>))
    image = inline_image(mail)

    expect(mail.mime_type).to eq('multipart/alternative')
    expect(mail.parts.map(&:mime_type)).to eq(%w[text/plain multipart/related])
    expect(mail.html_part.decoded).to include(%(<img src="cid:#{image.cid}" alt="Logo">), 'Olá')
    expect(mail.html_part.decoded).not_to include('data:image')
    expect(image.content_disposition).to start_with('inline')
    expect(image.decoded.b).to eq(png)
  end

  it 'attaches a repeated image once' do
    mail = deliver(%(<html><body><img src="#{data_uri}"><img src='#{data_uri}'></body></html>))

    expect(mail.all_parts.count { |part| part.mime_type == 'image/png' }).to eq(1)
    expect(mail.html_part.decoded.scan('cid:').size).to eq(2)
  end

  it 'keeps regular attachments' do
    mail = deliver(%(<html><body><img src="#{data_uri}"></body></html>), attachment: 'pdf content')

    expect(mail.mime_type).to eq('multipart/mixed')
    expect(mail.attachments.map(&:filename)).to include('document.pdf')
    expect(inline_image(mail).decoded.b).to eq(png)
  end

  it 'does not change emails without embedded images' do
    mail = deliver('<html><body><img src="https://example.com/logo.png"></body></html>')

    expect(mail.parts.map(&:mime_type)).to eq(%w[text/plain text/html])
    expect(mail.html_part.decoded).to include('https://example.com/logo.png')
  end
end
