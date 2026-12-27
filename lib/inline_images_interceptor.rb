# frozen_string_literal: true

# Gmail and several other clients do not display images embedded as data URIs,
# so they are sent as inline attachments referenced by Content-ID instead.
module InlineImagesInterceptor
  DATA_IMAGE_REGEXP = %r{(<img\b[^>]*?\bsrc\s*=\s*)(["'])data:image/(png|jpe?g|gif);base64,([A-Za-z0-9+/=\s]+)\2}i

  module_function

  def delivering_email(message)
    html_part = message.html_part

    return message unless html_part

    html, images = extract_images(html_part.decoded)

    return message if images.blank?

    HtmlToPlainTextInterceptor.replace_part(message.parts, html_part, build_related_part(html, images))

    message
  end

  def extract_images(html)
    images = {}

    result = html.gsub(DATA_IMAGE_REGEXP) do
      match = Regexp.last_match
      data = match[4].unpack1('m')
      sha1 = Digest::SHA1.hexdigest(data)
      subtype = match[3].downcase.sub('jpg', 'jpeg')

      images[sha1] ||= { data:, subtype:, cid: "#{sha1}@inline.image" }

      "#{match[1]}#{match[2]}cid:#{images[sha1][:cid]}#{match[2]}"
    end

    [result, images.values]
  end

  def build_related_part(html, images)
    related = Mail::Part.new(content_type: 'multipart/related')

    related.add_part(Mail::Part.new do
      content_type 'text/html; charset=UTF-8'
      body html
    end)

    images.each_with_index do |image, index|
      related.add_part(build_image_part(image, "image-#{index + 1}.#{image[:subtype]}"))
    end

    related
  end

  def build_image_part(image, filename)
    Mail::Part.new do
      content_type "image/#{image[:subtype]}; name=\"#{filename}\""
      content_transfer_encoding 'base64'
      content_disposition "inline; filename=\"#{filename}\""
      content_id "<#{image[:cid]}>"
      body [image[:data]].pack('m')
    end
  end
end
