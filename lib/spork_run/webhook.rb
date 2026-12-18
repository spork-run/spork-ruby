# frozen_string_literal: true

require "json"
require "openssl"

module SporkRun
  WEBHOOK_SIGNATURE_HEADER = "X-Spork-Signature"

  def self.verify_webhook_signature(raw_body, signature_header, webhook_secret, tolerance_seconds: 300, now_sec: Time.now.to_i)
    return false if signature_header.nil? || signature_header.empty? || webhook_secret.nil? || webhook_secret.empty? || tolerance_seconds < 0

    ts = nil
    signatures = []
    signature_header.split(",").each do |part|
      k, v = part.split("=", 2)
      next unless k && v

      k = k.strip
      v = v.strip
      if k == "t"
        return false if !ts.nil? || !/\A[0-9]+\z/.match?(v)

        parsed = v.to_i
        return false if parsed <= 0

        ts = parsed
      elsif k == "v1" && /\A[0-9a-fA-F]{64}\z/.match?(v) && signatures.length < 5
        signatures << v.downcase
      end
    end

    return false if ts.nil? || signatures.empty?
    return false if (now_sec - ts).abs > tolerance_seconds

    expected = OpenSSL::HMAC.hexdigest("SHA256", webhook_secret, "#{ts}.#{raw_body}")
    signatures.any? { |sig| secure_compare(sig, expected) }
  end

  def self.parse_webhook_event(raw_body, signature_header, webhook_secret, tolerance_seconds: 300, now_sec: Time.now.to_i)
    unless verify_webhook_signature(raw_body, signature_header, webhook_secret, tolerance_seconds: tolerance_seconds, now_sec: now_sec)
      raise Error, "Invalid or expired X-Spork-Signature header."
    end

    parsed = JSON.parse(raw_body.to_s)
    raise Error, "Webhook payload must be a JSON object." unless parsed.is_a?(Hash)

    parsed
  rescue JSON::ParserError => e
    raise Error, "Webhook payload is not valid JSON: #{e.message}"
  end

  def self.secure_compare(a, b)
    return false unless a.bytesize == b.bytesize

    l = a.unpack("C*")
    res = 0
    b.each_byte.with_index { |byte, i| res |= byte ^ l[i] }
    res == 0
  end
end
