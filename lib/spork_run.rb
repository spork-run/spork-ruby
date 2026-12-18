# frozen_string_literal: true

require "cgi"
require "json"
require "net/http"
require "openssl"
require "securerandom"
require "uri"
require_relative "spork_run/version"

module SporkRun
  SDK_HEADER = "spork-ruby/#{VERSION}"
  DEFAULT_BASE_URL = "https://api.spork.run"

  IDEMPOTENT_TOOL_PATHS = %w[
    /v1/bg-remove
    /v1/image
    /v1/pdf
    /v1/screenshot
    /v1/markdown
    /v1/extract
    /v1/transcribe
    /v1/image-generate
  ].freeze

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
  end

  BinaryResult = Struct.new(:data, :content_type, :job_id, :credits_charged, :result_url, keyword_init: true)

  # Constant-time verification for X-Spork-Signature: t=<unix>,v1=<hex>
  def self.verify_webhook_signature(raw_body, signature_header, webhook_secret, tolerance_seconds: 300, now_sec: Time.now.to_i)
    return false if signature_header.nil? || signature_header.empty? || webhook_secret.nil? || webhook_secret.empty?

    ts = nil
    signatures = []
    signature_header.split(",").each do |part|
      k, v = part.split("=", 2)
      next unless k && v

      k = k.strip
      v = v.strip
      if k == "t" && /\A\d+\z/.match?(v)
        ts = v.to_i
      elsif k == "v1" && /\A[0-9a-fA-F]{64}\z/.match?(v) && signatures.length < 5
        signatures << v.downcase
      end
    end

    return false if ts.nil? || signatures.empty?
    return false if (now_sec - ts).abs > tolerance_seconds

    expected = OpenSSL::HMAC.hexdigest("SHA256", webhook_secret, "#{ts}.#{raw_body}")
    signatures.any? { |sig| secure_compare(sig, expected) }
  end

  def self.secure_compare(a, b)
    return false unless a.bytesize == b.bytesize

    l = a.unpack("C*")
    res = 0
    b.each_byte.with_index { |byte, i| res |= byte ^ l[i] }
    res == 0
  end

  class Client
    def initialize(api_key:, base_url: DEFAULT_BASE_URL, timeout: 60, max_retries: 2, auto_idempotency_key: false, transport: nil)
      trimmed_key = api_key.to_s.strip
      raise ArgumentError, "SporkRun::Client requires a non-empty api_key." if trimmed_key.empty?

      uri = URI.parse(base_url.to_s.strip.sub(%r{/+\z}, ""))
      unless %w[https http].include?(uri.scheme) && uri.host && !uri.host.empty?
        raise ArgumentError, "SporkRun::Client base_url must be a valid https:// or http:// URL."
      end

      @api_key = trimmed_key
      @base_url = uri.to_s.sub(%r{/+\z}, "")
      @timeout = [1, timeout.to_f].max
      @max_retries = [[0, max_retries.to_i].max, 5].min
      @auto_idempotency_key = !!auto_idempotency_key
      @transport = transport || method(:default_transport)
    end

    def self.new_idempotency_key
      SecureRandom.uuid
    end

    # Process items with bounded thread concurrency while preserving input order.
    def batch(items, concurrency: 8, &block)
      list = items.to_a
      return [] if list.empty?

      workers = [[1, concurrency.to_i].max, list.length].min
      results = Array.new(list.length)
      queue = Queue.new
      list.each_with_index { |item, idx| queue << [item, idx] }
      error_mutex = Mutex.new
      first_error = nil

      threads = Array.new(workers) do
        Thread.new do
          loop do
            break if error_mutex.synchronize { !first_error.nil? }

            pair = begin
              queue.pop(true)
            rescue ThreadError
              nil
            end
            break unless pair

            item, idx = pair
            begin
              results[idx] = block.call(item)
            rescue StandardError => e
              error_mutex.synchronize { first_error ||= e }
              break
            end
          end
        end
      end

      threads.each(&:join)
      raise first_error if first_error

      results
    end

    # --- 0-Credit Inspection & Job Lifecycle ---
    def get_balance
      request_json("GET", "/v1/balance")
    end

    def estimate_cost(params)
      request_json("POST", "/v1/estimate", payload: params)
    end

    def list_jobs(limit: 25, tool: nil, status: nil, cursor: nil)
      q = { "limit" => [[1, limit.to_i].max, 50].min.to_s }
      q["tool"] = tool if tool && !tool.empty?
      q["status"] = status if status && !status.empty?
      q["cursor"] = cursor if cursor && !cursor.empty?
      request_json("GET", "/v1/jobs?#{URI.encode_www_form(q)}")
    end

    def get_job(job_id)
      request_json("GET", "/v1/jobs/#{CGI.escape(job_id.to_s)}")
    end

    def delete_job(job_id)
      request_json("DELETE", "/v1/jobs/#{CGI.escape(job_id.to_s)}")
    end

    def download_job(job_id)
      request_binary("GET", "/v1/jobs/#{CGI.escape(job_id.to_s)}/download")
    end

    def get_usage(days: 30)
      safe_days = [[1, days.to_i].max, 30].min
      request_json("GET", "/v1/usage?days=#{safe_days}")
    end

    def get_billing_packs
      request_json("GET", "/v1/billing/packs")
    end

    # --- Paid Media & Web Tools ---
    def remove_background(params, idempotency_key: nil)
      request_json("POST", "/v1/bg-remove", payload: params.merge("response" => "json"), idempotency_key: idempotency_key)
    end

    def remove_background_binary(params, idempotency_key: nil)
      request_binary("POST", "/v1/bg-remove", payload: params.merge("response" => "binary"), idempotency_key: idempotency_key)
    end

    def image_transform(params, idempotency_key: nil)
      request_json("POST", "/v1/image", payload: params.merge("response" => "json"), idempotency_key: idempotency_key)
    end

    def image_transform_binary(params, idempotency_key: nil)
      request_binary("POST", "/v1/image", payload: params.merge("response" => "binary"), idempotency_key: idempotency_key)
    end

    def html_to_pdf(params, idempotency_key: nil)
      request_json("POST", "/v1/pdf", payload: params.merge("response" => "json"), idempotency_key: idempotency_key)
    end

    def html_to_pdf_binary(params, idempotency_key: nil)
      request_binary("POST", "/v1/pdf", payload: params.merge("response" => "binary"), idempotency_key: idempotency_key)
    end

    def screenshot(params, idempotency_key: nil)
      request_json("POST", "/v1/screenshot", payload: params.merge("response" => "json"), idempotency_key: idempotency_key)
    end

    def screenshot_binary(params, idempotency_key: nil)
      request_binary("POST", "/v1/screenshot", payload: params.merge("response" => "binary"), idempotency_key: idempotency_key)
    end

    def url_to_markdown(params, idempotency_key: nil)
      request_json("POST", "/v1/markdown", payload: params, idempotency_key: idempotency_key)
    end

    def url_to_json(params, idempotency_key: nil)
      request_json("POST", "/v1/extract", payload: params, idempotency_key: idempotency_key)
    end

    def transcribe(params, idempotency_key: nil)
      request_json("POST", "/v1/transcribe", payload: params, idempotency_key: idempotency_key)
    end

    def generate_image(params, idempotency_key: nil)
      request_json("POST", "/v1/image-generate", payload: params.merge("response" => "json"), idempotency_key: idempotency_key)
    end

    def generate_image_binary(params, idempotency_key: nil)
      request_binary("POST", "/v1/image-generate", payload: params.merge("response" => "binary"), idempotency_key: idempotency_key)
    end

    # --- Webhooks ---
    def get_webhook_secret
      request_json("GET", "/v1/webhooks/secret")
    end

    def rotate_webhook_secret
      request_json("POST", "/v1/webhooks/secret/rotate", payload: {})
    end

    def test_webhook(webhook_url)
      request_json("POST", "/v1/webhooks/test", payload: { "webhook_url" => webhook_url })
    end

    def list_webhook_deliveries(limit: 25)
      safe_limit = [[1, limit.to_i].max, 100].min
      request_json("GET", "/v1/webhooks/deliveries?limit=#{safe_limit}")
    end

    private

    def default_transport(method, url, headers, body, timeout)
      uri = URI.parse(url)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == "https"
      http.open_timeout = timeout
      http.read_timeout = timeout

      req_class = case method
                  when "GET" then Net::HTTP::Get
                  when "POST" then Net::HTTP::Post
                  when "DELETE" then Net::HTTP::Delete
                  else raise ArgumentError, "Unsupported HTTP method: #{method}"
                  end
      req = req_class.new(uri.request_uri)
      headers.each { |k, v| req[k] = v }
      req.body = body unless body.nil?

      resp = http.request(req)
      resp_headers = {}
      resp.each_header { |k, v| resp_headers[k.downcase] = v }
      [resp.code.to_i, resp_headers, resp.body.to_s]
    end

    def parse_retry_after(val)
      return nil if val.nil?

      s = val.to_s.strip
      /\A\d+\z/.match?(s) ? s.to_i : nil
    end

    def execute(method, path, payload:, accept:, idempotency_key: nil)
      clean_path = path.split("?", 2).first
      if (idempotency_key.nil? || idempotency_key.empty?) && @auto_idempotency_key && method == "POST" && IDEMPOTENT_TOOL_PATHS.include?(clean_path)
        idempotency_key = self.class.new_idempotency_key
      end

      headers = {
        "Authorization" => "Bearer #{@api_key}",
        "Accept" => accept,
        "User-Agent" => SDK_HEADER,
        "X-Spork-SDK" => SDK_HEADER
      }
      raw_body = nil
      unless payload.nil?
        headers["Content-Type"] = "application/json"
        raw_body = JSON.generate(payload)
      end
      headers["Idempotency-Key"] = idempotency_key if idempotency_key && !idempotency_key.empty?

      can_retry = method == "GET" || (idempotency_key && !idempotency_key.empty? && IDEMPOTENT_TOOL_PATHS.include?(clean_path))
      attempts = can_retry ? 1 + @max_retries : 1
      url = "#{@base_url}#{path}"

      last = [0, {}, ""]
      attempts.times do |i|
        begin
          status, raw_headers, body = @transport.call(method, url, headers, raw_body, @timeout)
          norm_headers = {}
          raw_headers.each { |k, v| norm_headers[k.to_s.downcase] = v.to_s }
          last = [status.to_i, norm_headers, body.to_s]
        rescue Timeout::Error, IOError, SystemCallError
          raise if !can_retry || i == attempts - 1

          sleep([4.0, 0.3 * (2**i)].min)
          next
        end

        status = last[0]
        return last if !can_retry || i == attempts - 1 || ![429, 502, 503].include?(status)

        retry_after = parse_retry_after(last[1]["retry-after"])
        return last if status == 429 && retry_after && retry_after > 30

        delay = retry_after && retry_after.positive? ? [15.0, retry_after.to_f].min : [4.0, 0.3 * (2**i)].min
        sleep(delay)
      end

      last
    end

    def request_json(method, path, payload: nil, idempotency_key: nil)
      status, headers, body = execute(method, path, payload: payload, accept: "application/json", idempotency_key: idempotency_key)
      parsed = begin
        body.empty? ? {} : JSON.parse(body)
      rescue JSON::ParserError
        nil
      end
      unless parsed.is_a?(Hash)
        if status >= 200 && status < 300
          raise ApiError.new(status: status, code: "invalid_response", message: "Spork API returned non-JSON body on 2xx response.", request_id: headers["x-request-id"])
        end
        parsed = {}
      end
      if status < 200 || status >= 300
        raise ApiError.new(
          status: status,
          code: parsed["error"].is_a?(String) ? parsed["error"] : "http_#{status}",
          message: parsed["message"].is_a?(String) ? parsed["message"] : "Spork API error (HTTP #{status})",
          request_id: headers["x-request-id"],
          details: parsed,
          retry_after_seconds: parse_retry_after(headers["retry-after"])
        )
      end
      parsed
    end

    def request_binary(method, path, payload: nil, idempotency_key: nil)
      status, headers, body = execute(method, path, payload: payload, accept: "application/octet-stream, image/*, application/pdf", idempotency_key: idempotency_key)
      if status < 200 || status >= 300
        parsed = begin
          body.empty? ? {} : JSON.parse(body)
        rescue JSON::ParserError
          {}
        end
        parsed = {} unless parsed.is_a?(Hash)
        raise ApiError.new(
          status: status,
          code: parsed["error"].is_a?(String) ? parsed["error"] : "http_#{status}",
          message: parsed["message"].is_a?(String) ? parsed["message"] : "Spork API error (HTTP #{status})",
          request_id: headers["x-request-id"],
          details: parsed,
          retry_after_seconds: parse_retry_after(headers["retry-after"])
        )
      end

      BinaryResult.new(
        data: body,
        content_type: headers["content-type"] || "application/octet-stream",
        job_id: headers["x-job-id"],
        credits_charged: headers["x-credits-charged"].to_i,
        result_url: headers["x-result-url"].to_s.empty? ? nil : headers["x-result-url"]
      )
    end
  end
end
