# frozen_string_literal: true

module SporkRun
  class Error < StandardError; end

  class TransportError < Error; end

  class ApiError < Error
    attr_reader :status, :code, :request_id, :details, :retry_after_seconds, :raw_body

    def initialize(status:, code:, message:, request_id: nil, details: {}, retry_after_seconds: nil, raw_body: nil)
      super("[#{status} #{code}] #{message}")
      @status = status
      @code = code
      @request_id = request_id
      @details = details
      @retry_after_seconds = retry_after_seconds
      @raw_body = raw_body
    end

    def retryable?
      [429, 500, 502, 503, 504].include?(@status)
    end

    def rate_limited?
      @status == 429
    end

    def insufficient_credits?
      @status == 402
    end
  end

  BinaryResult = Struct.new(:data, :content_type, :job_id, :credits_charged, :result_url, :credits_remaining, :idempotent_replayed, :partial_load, keyword_init: true)
  RawTextResult = Struct.new(:text, :content_type, :job_id, :credits_charged, :credits_remaining, :idempotent_replayed, keyword_init: true)
end
