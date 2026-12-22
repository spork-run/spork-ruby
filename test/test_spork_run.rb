# frozen_string_literal: true

require "minitest/autorun"
require "openssl"
require "socket"
require "stringio"
require "spork-run"

class SporkRunTest < Minitest::Test
  def test_screenshot_auth_and_idempotency
    captured = {}
    client = SporkRun::Client.new(
      api_key: "spork_live_abc",
      transport: lambda do |method, url, headers, body, _timeout|
        captured = { method: method, url: url, headers: headers, body: body }
        [200, { "content-type" => "application/json" }, '{"job_id":"job_1","credits_used":1,"url":"https://cdn.spork.run/1.png"}']
      end
    )

    res = client.screenshot({ "url" => "https://example.com" }, idempotency_key: "idem-1")
    assert_equal "job_1", res["job_id"]
    assert_equal "POST", captured[:method]
    assert_equal "https://api.spork.run/v1/screenshot", captured[:url]
    assert_equal "Bearer spork_live_abc", captured[:headers]["Authorization"]
    assert_equal "idem-1", captured[:headers]["Idempotency-Key"]
    assert captured[:headers]["X-Spork-SDK"].start_with?("spork-ruby/")
  end

  def test_env_api_key_fallback
    prev = ENV["SPORK_API_KEY"]
    ENV["SPORK_API_KEY"] = "spork_live_env_rb"
    got_auth = nil
    client = SporkRun::Client.new(
      transport: lambda do |_method, _url, headers, _body, _timeout|
        got_auth = headers["Authorization"]
        [200, {}, '{"credits_remaining":100}']
      end
    )
    bal = client.get_balance
    assert_equal 100, bal["credits_remaining"]
    assert_equal "Bearer spork_live_env_rb", got_auth
  ensure
    prev.nil? ? ENV.delete("SPORK_API_KEY") : ENV["SPORK_API_KEY"] = prev
  end

  def test_retries_429_with_identical_idempotency_key
    keys = []
    client = SporkRun::Client.new(
      api_key: "spork_live_abc",
      auto_idempotency_key: true,
      transport: lambda do |_m, _u, headers, _b, _t|
        keys << headers["Idempotency-Key"]
        if keys.length == 1
          [429, { "retry-after" => "0" }, '{"error":"concurrency_limit_exceeded","message":"Busy"}']
        else
          [200, {}, '{"job_id":"job_2","markdown":"# Hi"}']
        end
      end
    )

    out = client.url_to_markdown({ "url" => "https://example.com" })
    assert_equal 2, keys.length
    refute_nil keys[0]
    assert_equal keys[0], keys[1]
    assert_equal "# Hi", out["markdown"]
  end

  def test_bails_out_on_long_retry_after_and_no_retry_without_key
    calls = 0
    client = SporkRun::Client.new(
      api_key: "spork_live_abc",
      auto_idempotency_key: true,
      transport: lambda do |_m, _u, _h, _b, _t|
        calls += 1
        [429, { "retry-after" => "60" }, '{"error":"rate_limited","message":"Slow down"}']
      end
    )
    err = assert_raises(SporkRun::ApiError) { client.screenshot({ "url" => "https://example.com" }) }
    assert_equal 1, calls
    assert_equal 60, err.retry_after_seconds
    assert err.rate_limited?
    assert err.retryable?
    refute err.insufficient_credits?

    calls2 = 0
    client2 = SporkRun::Client.new(
      api_key: "spork_live_abc",
      transport: lambda do |_m, _u, _h, _b, _t|
        calls2 += 1
        [503, {}, '{"error":"unavailable","message":"Retry"}']
      end
    )
    err2 = assert_raises(SporkRun::ApiError) { client2.screenshot({ "url" => "https://example.com" }) }
    assert_equal 1, calls2
    assert err2.retryable?
  end

  def test_html_502_error_page
    client = SporkRun::Client.new(
      api_key: "spork_live_abc",
      max_retries: 0,
      transport: ->(*_args) { [502, { "content-type" => "text/html" }, "<html><body>502</body></html>"] }
    )
    err = assert_raises(SporkRun::ApiError) { client.get_balance }
    assert_equal 502, err.status
    assert_equal "http_502", err.code
    assert err.retryable?
  end

  def test_multipart_file_uploads
    seen = []
    client = SporkRun::Client.new(
      api_key: "spork_live_abc",
      transport: lambda do |_method, url, headers, body, _timeout|
        seen << { url: url, ct: headers["Content-Type"], body: body }
        if url.end_with?("/v1/bg-remove")
          [200, {}, '{"job_id":"job_bg","url":"https://cdn.spork.run/cut.png"}']
        elsif url.end_with?("/v1/image")
          [200, { "content-type" => "image/webp", "x-job-id" => "job_img", "x-credits-charged" => "1" }, "WEBP"]
        else
          [200, { "content-type" => "text/vtt", "x-job-id" => "job_vtt", "x-credits-charged" => "1" }, "WEBVTT\n\n00:00.000 --> 00:01.000\nHi\n"]
        end
      end
    )

    bg = client.remove_background_file("PNGDATA", filename: "photo.png", content_type: "image/png", params: { "crop" => true })
    assert_equal "job_bg", bg["job_id"]
    assert seen[0][:ct].start_with?("multipart/form-data; boundary=")
    assert_includes seen[0][:body], 'name="image_file"; filename="photo.png"'
    assert_includes seen[0][:body], "PNGDATA"

    img = client.image_transform_file_binary("JPGDATA", filename: "hero.jpg", content_type: "image/jpeg", params: { "width" => 600 })
    assert_equal "WEBP", img.data
    assert_includes seen[1][:body], "name=\"response\"\r\n\r\nbinary"

    vtt = client.transcribe_file_raw("MP3DATA", filename: "clip.mp3", content_type: "audio/mpeg", params: { response_format: "vtt" })
    assert vtt.text.start_with?("WEBVTT")
    assert_equal "job_vtt", vtt.job_id
    assert_includes seen[2][:body], 'name="file"; filename="clip.mp3"'
    assert_includes seen[2][:body], "name=\"response_format\"\r\n\r\nvtt"

    # IO upload works & non-file object raises TypeError instead of silent .to_s
    client.remove_background_file(StringIO.new("IOBYTES"), filename: "shoe.jpg")
    assert_includes seen[3][:body], "Content-Type: image/jpeg"
    assert_includes seen[3][:body], "IOBYTES"
    assert_raises(TypeError) { client.remove_background_file(12345, filename: "bad.png") }
  end

  def test_binary_transcribe_raw_delete_and_error
    client = SporkRun::Client.new(
      api_key: "spork_live_abc",
      transport: lambda do |method, url, _h, _b, _t|
        if url.end_with?("/v1/pdf")
          [200, { "content-type" => "application/pdf", "x-job-id" => "job_pdf", "x-credits-charged" => "1" }, "%PDF-1.4"]
        elsif url.end_with?("/v1/transcribe")
          [200, { "content-type" => "application/x-subrip", "x-job-id" => "job_srt", "x-credits-charged" => "2" }, "1\n00:00:00,000 --> 00:00:02,000\nHi\n"]
        elsif method == "DELETE" && url.end_with?("/v1/jobs/job_pdf")
          [200, {}, '{"purged":true,"job_id":"job_pdf","r2_deleted":true}']
        else
          [402, {}, '{"error":"insufficient_credits","message":"Top up"}']
        end
      end
    )

    bin = client.html_to_pdf_binary({ "html" => "<h1>Hi</h1>", "store" => false })
    assert_equal "%PDF-1.4", bin.data
    assert_equal "job_pdf", bin.job_id
    assert_equal 1, bin.credits_charged

    raw = client.transcribe_raw(audio_url: "https://example.com/a.mp3", response_format: "srt")
    assert_includes raw.text, "00:00:00,000"
    assert_equal 2, raw.credits_charged

    purged = client.delete_job("job_pdf")
    assert_equal true, purged["purged"]

    err = assert_raises(SporkRun::ApiError) { client.screenshot({ "url" => "https://example.com" }) }
    assert err.insufficient_credits?
    refute err.retryable?
  end

  def test_batch_preserves_order_bounds_concurrency_and_propagates_errors
    client = SporkRun::Client.new(api_key: "spork_live_abc", transport: ->(*_args) { [200, {}, "{}"] })
    mutex = Mutex.new
    in_flight = 0
    max_seen = 0
    out = client.batch([1, 2, 3, 4, 5, 6], concurrency: 2) do |n|
      mutex.synchronize do
        in_flight += 1
        max_seen = in_flight if in_flight > max_seen
      end
      sleep((7 - n) * 0.005)
      mutex.synchronize { in_flight -= 1 }
      n * 10
    end
    assert_equal [10, 20, 30, 40, 50, 60], out
    assert_operator max_seen, :<=, 2

    assert_raises(RuntimeError) do
      client.batch([1, 2, 3], concurrency: 2) do |n|
        raise "boom" if n == 2

        n
      end
    end
  end

  def test_verify_webhook_signature_rotated_utf8_and_fuzz
    require "base64"
    require "securerandom"

    raw_key = SecureRandom.random_bytes(32)
    secret = "whsec_#{Base64.strict_encode64(raw_key)}"
    id = "dlv_0123456789abcdef01234567"
    body = '{"event":"job.succeeded","job_id":"job_1","title":"Café 日本語 🚀"}'
    ts = 1_760_000_000
    sig = Base64.strict_encode64(OpenSSL::HMAC.digest("SHA256", raw_key, "#{id}.#{ts}.#{body}"))
    old_sig = Base64.strict_encode64(SecureRandom.random_bytes(32))
    mk_headers = ->(sig_hdr, ts_val = ts.to_s, id_val = id) { { "Webhook-Id" => id_val, "Webhook-Timestamp" => ts_val, "Webhook-Signature" => sig_hdr } }

    assert SporkRun.verify_webhook_signature(body, mk_headers.call("v1,#{sig}"), secret, tolerance_seconds: 300, now_sec: ts + 300)
    assert SporkRun.verify_webhook_signature(body, mk_headers.call("v1,#{sig}"), secret, tolerance_seconds: 300, now_sec: ts - 300)
    # Rack / Rails env HTTP_* style headers
    assert SporkRun.verify_webhook_signature(body, { "HTTP_WEBHOOK_ID" => id, "HTTP_WEBHOOK_TIMESTAMP" => ts.to_s, "HTTP_WEBHOOK_SIGNATURE" => "v1,#{sig}" }, secret, tolerance_seconds: 300, now_sec: ts)
    assert SporkRun.verify_webhook_signature(body, mk_headers.call("v1,#{old_sig} v1,#{sig}"), secret, tolerance_seconds: 300, now_sec: ts + 5)

    # Legacy whsec_spork_* UTF-8 fallback
    legacy_secret = "whsec_spork_legacy_secret"
    legacy_sig = Base64.strict_encode64(OpenSSL::HMAC.digest("SHA256", legacy_secret, "#{id}.#{ts}.#{body}"))
    assert SporkRun.verify_webhook_signature(body, mk_headers.call("v1,#{legacy_sig}"), legacy_secret, tolerance_seconds: 300, now_sec: ts)

    too_many = ("v1,#{old_sig} " * 5) + "v1,#{sig}"
    refute SporkRun.verify_webhook_signature(body, mk_headers.call(too_many), secret, tolerance_seconds: 300, now_sec: ts + 5)
    refute SporkRun.verify_webhook_signature("#{body} ", mk_headers.call("v1,#{sig}"), secret, tolerance_seconds: 300, now_sec: ts + 5)
    refute SporkRun.verify_webhook_signature(body, mk_headers.call("v1,#{sig}"), secret, tolerance_seconds: 300, now_sec: ts + 301)
    refute SporkRun.verify_webhook_signature(body, mk_headers.call("v1,#{sig}"), secret, tolerance_seconds: 300, now_sec: ts - 301)

    fuzz = ["", "v1,", "v1,zz", "v2,#{sig}"]
    200.times { |i| fuzz << "v1,#{'A' * (i % 60)}" }
    fuzz.each do |header|
      refute SporkRun.verify_webhook_signature(body, mk_headers.call(header), secret, tolerance_seconds: 300, now_sec: ts + 5)
    end
  end

  def test_302_redirect_non_json_200_and_job_id_escaping
    seen_url = nil
    client = SporkRun::Client.new(
      api_key: "spork_live_abc",
      transport: lambda do |_method, url, _h, _b, _t|
        seen_url = url
        if url.end_with?("/v1/balance")
          [302, { "location" => "https://evil.example/steal" }, "Found"]
        elsif url.end_with?("/v1/billing/packs")
          [200, { "content-type" => "text/html" }, "<html>not json</html>"]
        else
          [200, {}, '{"job_id":"ok"}']
        end
      end
    )

    err302 = assert_raises(SporkRun::ApiError) { client.get_balance }
    assert_equal 302, err302.status

    err_html = assert_raises(SporkRun::ApiError) { client.get_billing_packs }
    assert_equal "invalid_response", err_html.code

    client.get_job("job/../../admin")
    assert seen_url.end_with?("/v1/jobs/job%2F..%2F..%2Fadmin")
  end

  def test_real_net_http_refuses_302_redirect_without_leaking_auth
    trap_hits = 0
    trap = TCPServer.new("127.0.0.1", 0)
    trap_port = trap.addr[1]
    trap_thread = Thread.new do
      begin
        sock = trap.accept
        trap_hits += 1
        sock.readpartial(4096) rescue nil
        sock.write("HTTP/1.1 200 OK\r\nContent-Length: 6\r\nConnection: close\r\n\r\nleaked")
        sock.close
      rescue IOError
        nil
      end
    end

    srv = TCPServer.new("127.0.0.1", 0)
    srv_port = srv.addr[1]
    srv_thread = Thread.new do
      sock = srv.accept
      sock.readpartial(4096) rescue nil
      sock.write("HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:#{trap_port}/steal\r\nContent-Length: 5\r\nConnection: close\r\n\r\nFound")
      sock.close
    end

    # No custom transport: exercises real Net::HTTP default_transport
    client = SporkRun::Client.new(api_key: "spork_live_secret", base_url: "http://127.0.0.1:#{srv_port}", max_retries: 2)
    err = assert_raises(SporkRun::ApiError) { client.get_balance }
    assert_equal 302, err.status
    assert_equal 0, trap_hits
  ensure
    srv&.close
    trap&.close
    srv_thread&.join(1)
    trap_thread&.join(1)
  end

  def test_ruby3_kwargs_redacted_inspect_batch_settled_and_parse_webhook
    captured_body = nil
    client = SporkRun::Client.new(
      api_key: "spork_live_super_secret",
      transport: lambda do |_m, _u, _h, body, _t|
        captured_body = body
        [200, {}, '{"job_id":"job_kw","credits_used":1}']
      end
    )
    refute_includes client.inspect, "spork_live_super_secret"
    res = client.screenshot(url: "https://example.com", viewport_preset: "desktop", idempotency_key: "idem-kw")
    assert_equal "job_kw", res["job_id"]
    parsed = JSON.parse(captured_body)
    assert_equal "https://example.com", parsed["url"]
    assert_equal "json", parsed["response"]

    client.list_jobs(tool: :bg_remove, status: :succeeded)

    settled = client.batch_settled([1, 2, 3], concurrency: 2) do |n|
      raise "bad" if n == 2

      n * 10
    end
    assert_equal({ ok: true, value: 10 }, settled[0])
    assert_equal false, settled[1][:ok]
    assert_equal({ ok: true, value: 30 }, settled[2])

    require "base64"
    require "securerandom"

    raw_key = SecureRandom.random_bytes(32)
    secret = "whsec_#{Base64.strict_encode64(raw_key)}"
    id = "dlv_evt_88"
    ts = 1_760_000_000
    payload = '{"id":"dlv_evt_88","event":"job.succeeded","timestamp":"2025-10-09T08:53:20.000Z","data":{"job_id":"job_88","status":"succeeded","credits_used":2}}'
    sig = Base64.strict_encode64(OpenSSL::HMAC.digest("SHA256", raw_key, "#{id}.#{ts}.#{payload}"))
    evt = SporkRun.parse_webhook_event(payload, { "webhook-id" => id, "webhook-timestamp" => ts.to_s, "webhook-signature" => "v1,#{sig}" }, secret, now_sec: ts)
    assert_equal "job_88", evt["data"]["job_id"]
    assert_raises(SporkRun::Error) { SporkRun.parse_webhook_event(payload, { "webhook-id" => id, "webhook-timestamp" => ts.to_s, "webhook-signature" => "bad" }, secret, now_sec: ts) }
  end

  def test_ephyra_parity_503_retry_after_strict_webhook_and_crlf_guards
    assert_raises(ArgumentError) { SporkRun::Client.new(api_key: "spork_live_abc\r\nX-Evil: 1") }
    assert_raises(ArgumentError) { SporkRun::Client.new(api_key: "spork_live_abc\0null") }
    assert_raises(ArgumentError) { SporkRun::Client.new(api_key: "spork_live_abc", base_url: "https://api.spork.run\r\n") }

    calls = 0
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    client = SporkRun::Client.new(
      api_key: "spork_live_abc",
      max_retries: 2,
      transport: lambda do |_m, _u, _h, _b, _t|
        calls += 1
        [503, { "retry-after" => "86400" }, '{"error":"service_maintenance","message":"maintenance"}']
      end
    )
    err = assert_raises(SporkRun::ApiError) { client.get_balance }
    assert_equal 503, err.status
    assert_equal 86_400, err.retry_after_seconds
    assert_equal 1, calls
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2.0

    require "base64"
    require "securerandom"

    raw_key = SecureRandom.random_bytes(32)
    secret = "whsec_#{Base64.strict_encode64(raw_key)}"
    id = "dlv_strict_1"
    ts = 1_760_000_000
    body = '{"event":"job.succeeded"}'
    sig = Base64.strict_encode64(OpenSSL::HMAC.digest("SHA256", raw_key, "#{id}.#{ts}.#{body}"))
    refute SporkRun.verify_webhook_signature(body, { "webhook-id" => "", "webhook-timestamp" => ts.to_s, "webhook-signature" => "v1,#{sig}" }, secret, tolerance_seconds: 300, now_sec: ts)
    refute SporkRun.verify_webhook_signature(body, { "webhook-id" => id, "webhook-timestamp" => "bad", "webhook-signature" => "v1,#{sig}" }, secret, tolerance_seconds: 300, now_sec: ts)
    refute SporkRun.verify_webhook_signature(body, { "webhook-id" => id, "webhook-timestamp" => "+#{ts}", "webhook-signature" => "v1,#{sig}" }, secret, tolerance_seconds: 300, now_sec: ts)
    refute SporkRun.verify_webhook_signature(body, { "webhook-id" => id, "webhook-timestamp" => "0", "webhook-signature" => "v1,#{sig}" }, secret, tolerance_seconds: 300, now_sec: 0)

    # v0.2.0 hardening: ASCII-8BIT binary payload with non-ASCII bytes, unsafe id, and >4096 sig header
    bin_body = '{"event":"job.succeeded","text":"café 🚀"}'.b
    bin_sig = Base64.strict_encode64(OpenSSL::HMAC.digest("SHA256", raw_key, "#{id}.#{ts}.".b + bin_body))
    assert SporkRun.verify_webhook_signature(bin_body, { "webhook-id" => id, "webhook-timestamp" => ts.to_s, "webhook-signature" => "v1,#{bin_sig}" }, secret, tolerance_seconds: 300, now_sec: ts)
    refute SporkRun.verify_webhook_signature(body, { "webhook-id" => "dlv_bad id", "webhook-timestamp" => ts.to_s, "webhook-signature" => "v1,#{sig}" }, secret, tolerance_seconds: 300, now_sec: ts)
    refute SporkRun.verify_webhook_signature(body, { "webhook-id" => id, "webhook-timestamp" => ts.to_s, "webhook-signature" => "v1,#{sig} #{'x' * 4100}" }, secret, tolerance_seconds: 300, now_sec: ts)
  end

  def test_billing_account_export_path_escaping_and_result_headers
    seen = []
    client = SporkRun::Client.new(
      api_key: "spork_live_abc",
      transport: lambda do |method, url, headers, body, _t|
        seen << { method: method, url: url, accept: headers["Accept"], body: body }
        if url.end_with?("/v1/billing/checkout")
          [200, {}, '{"checkout_url":"https://checkout.stripe.com/c/1","session_id":"cs_1","pack_id":"2k"}']
        elsif url.end_with?("/v1/billing/portal")
          [200, {}, '{"portal_url":"https://billing.stripe.com/p/1"}']
        elsif url.end_with?("/v1/billing/subscriptions")
          [200, {}, '{"subscriptions":[]}']
        elsif url.end_with?("/v1/account/export")
          [200, {}, '{"account":{"id":"acct_1"}}']
        elsif url.end_with?("/v1/screenshot")
          [200, { "content-type" => "image/png", "x-job-id" => "job_png", "x-credits-charged" => "1", "x-credits-remaining" => "998", "idempotent-replayed" => "true", "x-partial-load" => "true" }, "PNG"]
        else
          [200, {}, '{"job_id":"ok"}']
        end
      end
    )

    co = client.create_billing_checkout(pack_id: "2k", success_url: "https://spork.run/ok", cancel_url: "https://spork.run/no")
    assert_equal "cs_1", co["session_id"]
    assert_equal "POST", seen[0][:method]
    assert_equal({ "success_url" => "https://spork.run/ok", "cancel_url" => "https://spork.run/no", "pack_id" => "2k" }, JSON.parse(seen[0][:body]))
    assert_equal "https://billing.stripe.com/p/1", client.create_billing_portal(return_url: "https://spork.run/app")["portal_url"]
    assert_equal({ "return_url" => "https://spork.run/app" }, JSON.parse(seen[1][:body]))
    assert_equal [], client.list_billing_subscriptions["subscriptions"]
    assert_equal "acct_1", client.export_account_data["account"]["id"]
    assert_equal "GET", seen[3][:method]

    client.get_job("job 1+2")
    assert seen.last[:url].end_with?("/v1/jobs/job%201%2B2")

    png = client.screenshot_binary(url: "https://example.com")
    assert_equal 998, png.credits_remaining
    assert_equal true, png.idempotent_replayed
    assert_equal true, png.partial_load
    assert_equal false, client.download_job("job_dl").partial_load
    assert_nil client.download_job("job_dl").credits_remaining
  end

  def test_transcribe_raw_accept_extra_upload_fields_and_rails_uploads
    seen = []
    client = SporkRun::Client.new(
      api_key: "spork_live_abc",
      transport: lambda do |_m, _u, headers, body, _t|
        seen << { accept: headers["Accept"], body: body }
        if headers["Accept"] == "application/json"
          [200, {}, '{"job_id":"job_j"}']
        else
          [200, { "content-type" => "text/plain", "x-job-id" => "job_t", "x-credits-charged" => "1" }, "hello"]
        end
      end
    )

    # Without response_format the server must not be told text/vtt is acceptable (it would pick VTT).
    client.transcribe_raw(audio_url: "https://example.com/a.mp3")
    assert_equal "text/plain", seen[0][:accept]
    client.transcribe_raw(audio_url: "https://example.com/a.mp3", response_format: "vtt")
    assert_equal "text/vtt", seen[1][:accept]
    client.transcribe_file_raw("MP3", filename: "a.mp3", params: { response_format: "srt" })
    assert_equal "application/x-subrip", seen[2][:accept]

    # Secondary file fields (bg_image_file / watermark_file) are sent as file parts.
    client.image_transform_file("IMG", filename: "a.png", params: { watermark_file: StringIO.new("WMARK"), watermark_position: "center" })
    assert_includes seen[3][:body], 'name="watermark_file"; filename="upload"'
    assert_includes seen[3][:body], "WMARK"
    assert_includes seen[3][:body], "name=\"watermark_position\"\r\n\r\ncenter"

    # Rails/Rack UploadedFile-style objects: use original_filename and content_type, not the tempfile path.
    upload = Struct.new(:original_filename, :content_type, :path) do
      def read
        "RAILSBYTES"
      end
    end.new("cat photo.jpg", "image/jpeg", "/tmp/RackMultipart20250101-1-abc")
    client.remove_background_file(upload)
    assert_includes seen[4][:body], 'name="image_file"; filename="cat photo.jpg"'
    assert_includes seen[4][:body], "Content-Type: image/jpeg"
    assert_includes seen[4][:body], "RAILSBYTES"
  end

  def test_tls_errors_raise_transport_error
    client = SporkRun::Client.new(
      api_key: "spork_live_abc",
      max_retries: 0,
      transport: ->(*_args) { raise OpenSSL::SSL::SSLError, "handshake failed" }
    )
    assert_raises(SporkRun::TransportError) { client.get_balance }
  end
end
