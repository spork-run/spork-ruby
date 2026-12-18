# frozen_string_literal: true

module SporkRun
  class ApiError < StandardError
    attr_reader :status, :code, :request_id, :details, :retry_after_seconds

    def initialize(status:, code:, message:, request_id: nil, details: {}, retry_after_seconds: nil)
      super("[#{status} #{code}] #{message}")
      @status = status
      @code = code
      @request_id = request_id
      @details = details
      @retry_after_seconds = retry_after_seconds
    end

    def retryable?
      [429, 502, 503, 504].include?(@status)
    end

    def rate_limited?
      @status == 429
    end

    def insufficient_credits?
      @status == 402
    end
  end

  BinaryResult = Struct.new(:data, :content_type, :job_id, :credits_charged, :result_url, keyword_init: true)
  RawTextResult = Struct.new(:text, :content_type, :job_id, :credits_charged, keyword_init: true)
end
