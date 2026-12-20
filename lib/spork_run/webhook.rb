# frozen_string_literal: true

require "json"
require "openssl"

module SporkRun
  WEBHOOK_ID_HEADER = "webhook-id"
  WEBHOOK_TIMESTAMP_HEADER = "webhook-timestamp"
  WEBHOOK_SIGNATURE_HEADER = "webhook-signature"
  MAX_WEBHOOK_ID_LENGTH = 256
  MAX_SIGNATURE_HEADER_LENGTH = 4096

  def self.fetch_webhook_header(headers, name)
    return "" unless headers.respond_to?(:each)

    target = name.downcase
    rack_target = "http_#{target.tr('-', '_')}"
    headers.each do |k, v|
      next unless k

      norm = k.to_s.downcase
      if norm == target || norm == rack_target
        val = v.is_a?(Array) ? v.first : v
        return val.to_s.strip
      end
    end
    ""
  end

  def self.decode_base64_strict(str)
    return nil if str.nil? || str.empty? || (str.bytesize % 4) != 0 || !/\A[A-Za-z0-9+\/]+={0,2}\z/.match?(str)

    # String#unpack1("m0") is strict Base64 without the base64 gem (bundled, not default, since Ruby 3.4).
    decoded = str.unpack1("m0")
    decoded.empty? ? nil : decoded
  rescue ArgumentError
    nil
  end

  def self.decode_webhook_secret(webhook_secret)
    if webhook_secret.start_with?("whsec_")
      decoded = decode_base64_strict(webhook_secret[6..])
      return decoded if decoded
    end
    webhook_secret.b
  end

  def self.verify_webhook_signature(raw_body, headers, webhook_secret, tolerance_seconds: 300, now_sec: Time.now.to_i)
    return false if headers.nil? || webhook_secret.nil? || webhook_secret.empty? || tolerance_seconds < 0

    webhook_id = fetch_webhook_header(headers, WEBHOOK_ID_HEADER)
    webhook_ts = fetch_webhook_header(headers, WEBHOOK_TIMESTAMP_HEADER)
    webhook_sig = fetch_webhook_header(headers, WEBHOOK_SIGNATURE_HEADER)
    return false if webhook_id.empty? || webhook_id.bytesize > MAX_WEBHOOK_ID_LENGTH
    return false if /[\x00-\x20\x7f]/.match?(webhook_id)
    return false if webhook_ts.empty? || webhook_sig.empty? || webhook_sig.bytesize > MAX_SIGNATURE_HEADER_LENGTH
    return false unless /\A[0-9]+\z/.match?(webhook_ts)

    ts = webhook_ts.to_i
    return false if ts <= 0
    return false if (now_sec - ts).abs > tolerance_seconds

    signatures = []
    webhook_sig.split(/\s+/).each do |part|
      ver, b64 = part.split(",", 2)
      next unless ver == "v1" && b64

      decoded = decode_base64_strict(b64)
      if decoded && decoded.bytesize == 32
        signatures << decoded
        break if signatures.length >= 5
      end
    end
    return false if signatures.empty?

    key_bytes = decode_webhook_secret(webhook_secret)
    signed_payload = "#{webhook_id}.#{webhook_ts}.".b + raw_body.to_s.b
    expected = OpenSSL::HMAC.digest("SHA256", key_bytes, signed_payload)
    signatures.any? { |sig| secure_compare(sig, expected) }
  end

  def self.parse_webhook_event(raw_body, headers, webhook_secret, tolerance_seconds: 300, now_sec: Time.now.to_i)
    unless verify_webhook_signature(raw_body, headers, webhook_secret, tolerance_seconds: tolerance_seconds, now_sec: now_sec)
      raise Error, "Invalid or expired Standard Webhooks signature."
    end

    parsed = JSON.parse(raw_body.to_s)
    raise Error, "Webhook payload must be a JSON object." unless parsed.is_a?(Hash)

    parsed
  rescue JSON::ParserError => e
    raise Error, "Webhook payload is not valid JSON: #{e.message}"
  end

  def self.secure_compare(a, b)
    a_bin = a.to_s.b
    b_bin = b.to_s.b
    return false unless a_bin.bytesize == b_bin.bytesize

    if OpenSSL.respond_to?(:fixed_length_secure_compare)
      return OpenSSL.fixed_length_secure_compare(a_bin, b_bin)
    end

    l = a_bin.unpack("C*")
    res = 0
    b_bin.each_byte.with_index { |byte, i| res |= byte ^ l[i] }
    res == 0
  end
end
