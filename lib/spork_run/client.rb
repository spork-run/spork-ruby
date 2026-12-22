# frozen_string_literal: true

require "json"
require "net/http"
require "openssl"
require "pathname"
require "securerandom"
require "socket"
require "time"
require "uri"

module SporkRun
  SDK_HEADER = "spork-ruby/#{VERSION}"

  IDEMPOTENT_TOOL_PATHS = [
    Endpoints::BG_REMOVE,
    Endpoints::IMAGE,
    Endpoints::PDF,
    Endpoints::SCREENSHOT,
    Endpoints::MARKDOWN,
    Endpoints::EXTRACT,
    Endpoints::TRANSCRIBE,
    Endpoints::IMAGE_GENERATE
  ].freeze

  MIME_BY_EXT = {
    ".png" => "image/png",
    ".jpg" => "image/jpeg",
    ".jpeg" => "image/jpeg",
    ".webp" => "image/webp",
    ".avif" => "image/avif",
    ".gif" => "image/gif",
    ".mp3" => "audio/mpeg",
    ".wav" => "audio/wav",
    ".m4a" => "audio/mp4",
    ".ogg" => "audio/ogg",
    ".flac" => "audio/flac",
    ".mp4" => "video/mp4",
    ".webm" => "audio/webm"
  }.freeze

  class Client
    TRANSPORT_ERRORS = [Timeout::Error, IOError, SystemCallError, SocketError, OpenSSL::SSL::SSLError, Net::HTTPBadResponse].freeze

    def initialize(api_key: nil, base_url: DEFAULT_BASE_URL, timeout: 60, max_retries: 2, auto_idempotency_key: false, transport: nil)
      resolved = api_key.nil? ? ENV["SPORK_API_KEY"].to_s : api_key.to_s
      trimmed_key = resolved.gsub(/\A[ \t]+|[ \t]+\z/, "")
      raise ArgumentError, "SporkRun::Client requires a non-empty api_key (or SPORK_API_KEY env var)." if trimmed_key.empty?
      raise ArgumentError, "SporkRun::Client api_key must not contain control characters." if /[\x00-\x1f\x7f]/.match?(trimmed_key)

      raw_base = base_url.to_s
      raise ArgumentError, "SporkRun::Client base_url must not contain control characters." if /[\x00-\x1f\x7f]/.match?(raw_base)

      uri = URI.parse(raw_base.strip.sub(%r{/+\z}, ""))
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

    def inspect
      "#<SporkRun::Client base_url=#{@base_url.inspect} api_key=\"[REDACTED]\">"
    end

    def self.new_idempotency_key
      SecureRandom.uuid
    end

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

    def batch_settled(items, concurrency: 8, &block)
      list = items.to_a
      return [] if list.empty?

      workers = [[1, concurrency.to_i].max, list.length].min
      results = Array.new(list.length)
      queue = Queue.new
      list.each_with_index { |item, idx| queue << [item, idx] }

      threads = Array.new(workers) do
        Thread.new do
          loop do
            pair = begin
              queue.pop(true)
            rescue ThreadError
              nil
            end
            break unless pair

            item, idx = pair
            begin
              results[idx] = { ok: true, value: block.call(item) }
            rescue StandardError => e
              results[idx] = { ok: false, error: e }
            end
          end
        end
      end

      threads.each(&:join)
      results
    end

    def get_balance
      request_json("GET", Endpoints::BALANCE)
    end

    def estimate_cost(params = nil, **kwargs)
      request_json("POST", Endpoints::ESTIMATE, payload: normalize_params(params, kwargs))
    end

    def list_jobs(limit: 25, tool: nil, status: nil, cursor: nil)
      q = { "limit" => [[1, limit.to_i].max, 50].min.to_s }
      q["tool"] = tool.to_s unless tool.nil? || tool.to_s.empty?
      q["status"] = status.to_s unless status.nil? || status.to_s.empty?
      q["cursor"] = cursor.to_s unless cursor.nil? || cursor.to_s.empty?
      request_json("GET", "#{Endpoints::JOBS}?#{URI.encode_www_form(q)}")
    end

    def get_job(job_id)
      request_json("GET", "#{Endpoints::JOBS}/#{escape_path_segment(job_id)}")
    end

    def delete_job(job_id)
      request_json("DELETE", "#{Endpoints::JOBS}/#{escape_path_segment(job_id)}")
    end

    def download_job(job_id)
      request_binary("GET", "#{Endpoints::JOBS}/#{escape_path_segment(job_id)}/download")
    end

    def get_usage(days: 30)
      safe_days = [[1, days.to_i].max, 30].min
      request_json("GET", "#{Endpoints::USAGE}?days=#{safe_days}")
    end

    def get_billing_packs
      request_json("GET", Endpoints::BILLING_PACKS)
    end

    # Lists the workspace's Stripe subscriptions (0 credits).
    # @return [Hash] +{"subscriptions" => [...]}+
    def list_billing_subscriptions
      request_json("GET", Endpoints::BILLING_SUBSCRIPTIONS)
    end

    # Creates a Stripe Checkout session for a credit pack (+pack_id+) or a monthly plan (+plan_id+).
    # @param success_url [String] public https:// URL on an allowed origin
    # @param cancel_url [String] public https:// URL on an allowed origin
    # @param pack_id [String, nil] one of "2k", "11k", "25k", "150k"
    # @param plan_id [String, nil] one of "starter", "builder", "growth", "scale"
    # @return [Hash] includes +"checkout_url"+ and +"session_id"+
    def create_billing_checkout(success_url:, cancel_url:, pack_id: nil, plan_id: nil)
      payload = { "success_url" => success_url, "cancel_url" => cancel_url }
      payload["pack_id"] = pack_id.to_s unless pack_id.nil? || pack_id.to_s.empty?
      payload["plan_id"] = plan_id.to_s unless plan_id.nil? || plan_id.to_s.empty?
      request_json("POST", Endpoints::BILLING_CHECKOUT, payload: payload)
    end

    # Creates a Stripe Billing Portal session.
    # @param return_url [String] public https:// URL Stripe redirects back to
    # @return [Hash] +{"portal_url" => "..."}+
    def create_billing_portal(return_url:)
      request_json("POST", Endpoints::BILLING_PORTAL, payload: { "return_url" => return_url })
    end

    # Exports the account's data as JSON (GDPR Art. 15/20). Owner-only; limited to 5 exports per hour.
    # @return [Hash]
    def export_account_data
      request_json("GET", Endpoints::ACCOUNT_EXPORT)
    end

    def remove_background(params = nil, idempotency_key: nil, **kwargs)
      request_json("POST", Endpoints::BG_REMOVE, payload: normalize_params(params, kwargs).merge("response" => "json"), idempotency_key: idempotency_key)
    end

    def remove_background_binary(params = nil, idempotency_key: nil, **kwargs)
      request_binary("POST", Endpoints::BG_REMOVE, payload: normalize_params(params, kwargs).merge("response" => "binary"), idempotency_key: idempotency_key)
    end

    def remove_background_file(file, filename: nil, content_type: nil, params: {}, idempotency_key: nil)
      raw_bytes, name, mime = resolve_file_input(file, filename: filename, content_type: content_type)
      ct, body = encode_multipart("image_file", raw_bytes, name, mime, normalize_params(params).merge("response" => "json"))
      decode_json_response(*execute("POST", Endpoints::BG_REMOVE, raw_body: body, content_type: ct, accept: "application/json", idempotency_key: idempotency_key))
    end

    def remove_background_file_binary(file, filename: nil, content_type: nil, params: {}, idempotency_key: nil)
      raw_bytes, name, mime = resolve_file_input(file, filename: filename, content_type: content_type)
      ct, body = encode_multipart("image_file", raw_bytes, name, mime, normalize_params(params).merge("response" => "binary"))
      decode_binary_response(*execute("POST", Endpoints::BG_REMOVE, raw_body: body, content_type: ct, accept: "application/octet-stream, image/*", idempotency_key: idempotency_key))
    end

    def image_transform(params = nil, idempotency_key: nil, **kwargs)
      request_json("POST", Endpoints::IMAGE, payload: normalize_params(params, kwargs).merge("response" => "json"), idempotency_key: idempotency_key)
    end

    def image_transform_binary(params = nil, idempotency_key: nil, **kwargs)
      request_binary("POST", Endpoints::IMAGE, payload: normalize_params(params, kwargs).merge("response" => "binary"), idempotency_key: idempotency_key)
    end

    def image_transform_file(file, filename: nil, content_type: nil, params: {}, idempotency_key: nil)
      raw_bytes, name, mime = resolve_file_input(file, filename: filename, content_type: content_type)
      ct, body = encode_multipart("image_file", raw_bytes, name, mime, normalize_params(params).merge("response" => "json"))
      decode_json_response(*execute("POST", Endpoints::IMAGE, raw_body: body, content_type: ct, accept: "application/json", idempotency_key: idempotency_key))
    end

    def image_transform_file_binary(file, filename: nil, content_type: nil, params: {}, idempotency_key: nil)
      raw_bytes, name, mime = resolve_file_input(file, filename: filename, content_type: content_type)
      ct, body = encode_multipart("image_file", raw_bytes, name, mime, normalize_params(params).merge("response" => "binary"))
      decode_binary_response(*execute("POST", Endpoints::IMAGE, raw_body: body, content_type: ct, accept: "application/octet-stream, image/*", idempotency_key: idempotency_key))
    end

    def html_to_pdf(params = nil, idempotency_key: nil, **kwargs)
      request_json("POST", Endpoints::PDF, payload: normalize_params(params, kwargs).merge("response" => "json"), idempotency_key: idempotency_key)
    end

    def html_to_pdf_binary(params = nil, idempotency_key: nil, **kwargs)
      request_binary("POST", Endpoints::PDF, payload: normalize_params(params, kwargs).merge("response" => "binary"), idempotency_key: idempotency_key)
    end

    def screenshot(params = nil, idempotency_key: nil, **kwargs)
      request_json("POST", Endpoints::SCREENSHOT, payload: normalize_params(params, kwargs).merge("response" => "json"), idempotency_key: idempotency_key)
    end

    def screenshot_binary(params = nil, idempotency_key: nil, **kwargs)
      request_binary("POST", Endpoints::SCREENSHOT, payload: normalize_params(params, kwargs).merge("response" => "binary"), idempotency_key: idempotency_key)
    end

    def url_to_markdown(params = nil, idempotency_key: nil, **kwargs)
      request_json("POST", Endpoints::MARKDOWN, payload: normalize_params(params, kwargs), idempotency_key: idempotency_key)
    end

    def url_to_json(params = nil, idempotency_key: nil, **kwargs)
      request_json("POST", Endpoints::EXTRACT, payload: normalize_params(params, kwargs), idempotency_key: idempotency_key)
    end

    def transcribe(params = nil, idempotency_key: nil, **kwargs)
      request_json("POST", Endpoints::TRANSCRIBE, payload: normalize_params(params, kwargs).merge("response" => "json"), idempotency_key: idempotency_key)
    end

    def transcribe_raw(params = nil, idempotency_key: nil, **kwargs)
      fields = normalize_params(params, kwargs).merge("response" => "raw")
      decode_raw_text_response(*execute("POST", Endpoints::TRANSCRIBE, payload: fields, accept: raw_transcript_accept(fields), idempotency_key: idempotency_key))
    end

    def transcribe_file(file, filename: nil, content_type: nil, params: {}, idempotency_key: nil)
      raw_bytes, name, mime = resolve_file_input(file, filename: filename, content_type: content_type)
      ct, body = encode_multipart("file", raw_bytes, name, mime, normalize_params(params).merge("response" => "json"))
      decode_json_response(*execute("POST", Endpoints::TRANSCRIBE, raw_body: body, content_type: ct, accept: "application/json", idempotency_key: idempotency_key))
    end

    def transcribe_file_raw(file, filename: nil, content_type: nil, params: {}, idempotency_key: nil)
      raw_bytes, name, mime = resolve_file_input(file, filename: filename, content_type: content_type)
      fields = normalize_params(params).merge("response" => "raw")
      ct, body = encode_multipart("file", raw_bytes, name, mime, fields)
      decode_raw_text_response(*execute("POST", Endpoints::TRANSCRIBE, raw_body: body, content_type: ct, accept: raw_transcript_accept(fields), idempotency_key: idempotency_key))
    end

    def generate_image(params = nil, idempotency_key: nil, **kwargs)
      request_json("POST", Endpoints::IMAGE_GENERATE, payload: normalize_params(params, kwargs).merge("response" => "json"), idempotency_key: idempotency_key)
    end

    def generate_image_binary(params = nil, idempotency_key: nil, **kwargs)
      request_binary("POST", Endpoints::IMAGE_GENERATE, payload: normalize_params(params, kwargs).merge("response" => "binary"), idempotency_key: idempotency_key)
    end

    def get_webhook_secret
      request_json("GET", Endpoints::WEBHOOK_SECRET)
    end

    def rotate_webhook_secret
      request_json("POST", Endpoints::WEBHOOK_SECRET_ROTATE, payload: {})
    end

    def test_webhook(webhook_url, webhook_format: nil)
      payload = { "webhook_url" => webhook_url }
      payload["webhook_format"] = webhook_format if webhook_format && !webhook_format.to_s.empty?
      request_json("POST", Endpoints::WEBHOOK_TEST, payload: payload)
    end

    def list_webhook_deliveries(limit: 25)
      safe_limit = [[1, limit.to_i].max, 100].min
      request_json("GET", "#{Endpoints::WEBHOOK_DELIVERIES}?limit=#{safe_limit}")
    end

    private

    # Path segments must use %20 (not "+") for spaces and must escape "/".
    def escape_path_segment(value)
      URI.encode_www_form_component(value.to_s).gsub("+", "%20")
    end

    # The server picks VTT over plain text whenever Accept lists text/vtt, so only advertise the format asked for.
    def raw_transcript_accept(fields)
      case fields["response_format"].to_s.strip.downcase
      when "vtt" then "text/vtt"
      when "srt" then "application/x-subrip"
      else "text/plain"
      end
    end

    def normalize_params(params, kwargs = nil)
      out = {}
      if params
        raise TypeError, "params must be a Hash" unless params.is_a?(Hash)

        params.each { |k, v| out[k.to_s] = v }
      end
      kwargs&.each { |k, v| out[k.to_s] = v }
      out
    end

    def resolve_file_input(file, filename: nil, content_type: nil)
      inferred_name = filename
      raw_bytes = case file
                  when String
                    file
                  when Pathname
                    inferred_name ||= file.basename.to_s
                    file.binread
                  else
                    unless file.respond_to?(:read)
                      raise TypeError, "file must be a binary String, Pathname, File, or IO object (got #{file.class})"
                    end

                    # Rails/Rack uploads expose the browser filename and MIME type; their #path is a random tempfile.
                    if file.respond_to?(:original_filename) && !file.original_filename.to_s.empty?
                      inferred_name ||= file.original_filename.to_s
                    end
                    if (content_type.nil? || content_type.to_s.empty?) && file.respond_to?(:content_type) && file.content_type.is_a?(String)
                      content_type = file.content_type
                    end
                    inferred_name ||= File.basename(file.path) if file.respond_to?(:path) && file.path
                    file.binmode if file.respond_to?(:binmode)
                    file.read.to_s
                  end

      final_name = inferred_name.to_s.empty? ? "upload" : inferred_name.to_s
      final_ct = content_type
      if final_ct.nil? || final_ct.empty?
        final_ct = MIME_BY_EXT[File.extname(final_name).downcase] || "application/octet-stream"
      end
      [raw_bytes, final_name, final_ct]
    end

    def encode_multipart(file_field, file_bytes, filename, content_type, fields)
      boundary = "spork-#{SecureRandom.hex(16)}"
      safe_name = filename.to_s.tr("\"\r\n", "")
      safe_name = "upload" if safe_name.empty?
      safe_ct = content_type.to_s.tr("\r\n", "")
      safe_ct = "application/octet-stream" if safe_ct.empty?
      parts = []
      parts << +"--#{boundary}\r\nContent-Disposition: form-data; name=\"#{file_field}\"; filename=\"#{safe_name}\"\r\nContent-Type: #{safe_ct}\r\n\r\n"
      parts << file_bytes.b
      parts << +"\r\n"
      fields.each do |k, v|
        next if v.nil?

        safe_k = k.to_s.tr("\"\r\n", "")
        # Secondary uploads (bg_image_file, watermark_file) are passed in params as a Pathname or IO.
        if v.is_a?(Pathname) || v.respond_to?(:read)
          extra_bytes, extra_name, extra_ct = resolve_file_input(v)
          extra_name = extra_name.tr("\"\r\n", "")
          extra_name = "upload" if extra_name.empty?
          parts << +"--#{boundary}\r\nContent-Disposition: form-data; name=\"#{safe_k}\"; filename=\"#{extra_name}\"\r\nContent-Type: #{extra_ct.to_s.tr("\r\n", "")}\r\n\r\n"
          parts << extra_bytes.b
          parts << +"\r\n"
          next
        end

        val = case v
              when true then "true"
              when false then "false"
              when Hash, Array then JSON.generate(v)
              else v.to_s
              end
        parts << +"--#{boundary}\r\nContent-Disposition: form-data; name=\"#{safe_k}\"\r\n\r\n#{val}\r\n"
      end
      parts << +"--#{boundary}--\r\n"
      body = parts.map(&:b).join
      ["multipart/form-data; boundary=#{boundary}", body]
    end

    def default_transport(method, url, headers, body, timeout)
      uri = URI.parse(url)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == "https"
      http.open_timeout = [10, timeout].min
      http.ssl_timeout = [10, timeout].min if http.respond_to?(:ssl_timeout=)
      http.read_timeout = timeout
      http.write_timeout = timeout if http.respond_to?(:write_timeout=)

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
      return s.to_i if /\A\d+\z/.match?(s)

      begin
        delta = (Time.httpdate(s) - Time.now).ceil
        delta.negative? ? 0 : delta
      rescue ArgumentError
        nil
      end
    end

    def execute(method, path, payload: nil, raw_body: nil, content_type: nil, accept: "application/json", idempotency_key: nil)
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
      body_data = raw_body
      if !body_data.nil?
        headers["Content-Type"] = content_type if content_type && !content_type.empty?
      elsif !payload.nil?
        headers["Content-Type"] = "application/json"
        body_data = JSON.generate(payload)
      end
      headers["Idempotency-Key"] = idempotency_key if idempotency_key && !idempotency_key.empty?

      can_retry = method == "GET" || (idempotency_key && !idempotency_key.empty? && IDEMPOTENT_TOOL_PATHS.include?(clean_path))
      attempts = can_retry ? 1 + @max_retries : 1
      url = "#{@base_url}#{path}"

      last = [0, {}, ""]
      attempts.times do |i|
        begin
          status, raw_headers, body = @transport.call(method, url, headers, body_data, @timeout)
          norm_headers = {}
          raw_headers.each { |k, v| norm_headers[k.to_s.downcase] = v.to_s }
          last = [status.to_i, norm_headers, body.to_s]
        rescue *TRANSPORT_ERRORS => e
          raise TransportError, "Spork HTTP transport error: #{e.message}" if !can_retry || i == attempts - 1

          sleep([4.0, 0.3 * (2**i)].min + (rand * 0.4))
          next
        end

        status = last[0]
        return last if !can_retry || i == attempts - 1 || ![429, 502, 503, 504].include?(status)

        retry_after = parse_retry_after(last[1]["retry-after"])
        return last if retry_after && retry_after > 30

        jitter = rand * 0.4
        delay = retry_after && retry_after.positive? ? retry_after.to_f + jitter : [4.0, 0.3 * (2**i)].min + jitter
        sleep(delay)
      end

      last
    end

    def raise_api_error(status, headers, body)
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
        retry_after_seconds: parse_retry_after(headers["retry-after"]),
        raw_body: body.empty? ? nil : body[0, 2000]
      )
    end

    def decode_json_response(status, headers, body)
      raise_api_error(status, headers, body) if status < 200 || status >= 300

      parsed = begin
        body.empty? ? {} : JSON.parse(body)
      rescue JSON::ParserError
        nil
      end
      unless parsed.is_a?(Hash)
        raise ApiError.new(status: status, code: "invalid_response", message: "Non-JSON response on 2xx status.", request_id: headers["x-request-id"])
      end

      parsed
    end

    def decode_binary_response(status, headers, body)
      raise_api_error(status, headers, body) if status < 200 || status >= 300

      BinaryResult.new(
        data: body,
        content_type: headers["content-type"] || "application/octet-stream",
        job_id: headers["x-job-id"],
        credits_charged: headers["x-credits-charged"].to_i,
        result_url: headers["x-result-url"].to_s.empty? ? nil : headers["x-result-url"],
        credits_remaining: parse_optional_int(headers["x-credits-remaining"]),
        idempotent_replayed: headers["idempotent-replayed"].to_s.casecmp?("true"),
        partial_load: headers["x-partial-load"].to_s.casecmp?("true")
      )
    end

    def decode_raw_text_response(status, headers, body)
      raise_api_error(status, headers, body) if status < 200 || status >= 300

      RawTextResult.new(
        text: body.dup.force_encoding(Encoding::UTF_8),
        content_type: headers["content-type"] || "text/plain; charset=utf-8",
        job_id: headers["x-job-id"],
        credits_charged: headers["x-credits-charged"].to_i,
        credits_remaining: parse_optional_int(headers["x-credits-remaining"]),
        idempotent_replayed: headers["idempotent-replayed"].to_s.casecmp?("true")
      )
    end

    def parse_optional_int(val)
      s = val.to_s.strip
      /\A-?\d+\z/.match?(s) ? s.to_i : nil
    end

    def request_json(method, path, payload: nil, idempotency_key: nil)
      decode_json_response(*execute(method, path, payload: payload, accept: "application/json", idempotency_key: idempotency_key))
    end

    def request_binary(method, path, payload: nil, idempotency_key: nil)
      decode_binary_response(*execute(method, path, payload: payload, accept: "application/octet-stream, image/*, application/pdf", idempotency_key: idempotency_key))
    end
  end
end
