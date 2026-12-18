# frozen_string_literal: true

require "minitest/autorun"
require "openssl"
require_relative "../lib/spork_run"

class SporkRunClientTest < Minitest::Test
  def test_auth_headers_and_idempotency
    captured = nil
    transport = lambda do |method, url, headers, body, _timeout|
      captured = { method: method, url: url, headers: headers, body: body }
      [200, { "content-type" => "application/json", "x-request-id" => "req_1" }, '{"job_id":"job_1","credits_used":1}']
    end

    client = SporkRun::Client.new(api_key: "spork_live_abc", transport: transport)
    res = client.screenshot({ "url" => "https://example.com" }, idempotency_key: "idem-1")
    assert_equal "job_1", res["job_id"]
    assert_equal "Bearer spork_live_abc", captured[:headers]["Authorization"]
    assert_equal "idem-1", captured[:headers]["Idempotency-Key"]
    assert captured[:headers]["X-Spork-SDK"].start_with?("spork-ruby/")
  end

  def test_retries_429_with_auto_idempotency
    calls = 0
    transport = lambda do |_method, _url, _headers, _body, _timeout|
      calls += 1
      if calls == 1
        [429, { "retry-after" => "0" }, '{"error":"concurrency_limit_exceeded","message":"Busy"}']
      else
        [200, {}, '{"job_id":"job_2","markdown":"# Hello"}']
      end
    end

    client = SporkRun::Client.new(api_key: "spork_live_abc", auto_idempotency_key: true, transport: transport)
    out = client.url_to_markdown({ "url" => "https://example.com" })
    assert_equal 2, calls
    assert_equal "# Hello", out["markdown"]
  end

  def test_binary_and_batch
    transport = lambda do |_method, _url, _headers, _body, _timeout|
      [200, { "content-type" => "application/pdf", "x-job-id" => "job_pdf", "x-credits-charged" => "1" }, "%PDF-1.4"]
    end
    client = SporkRun::Client.new(api_key: "spork_live_abc", transport: transport)
    bin = client.html_to_pdf_binary({ "html" => "<h1>Hi</h1>", "store" => false })
    assert_equal "%PDF-1.4", bin.data
    assert_equal "job_pdf", bin.job_id
    assert_equal 1, bin.credits_charged

    out = client.batch([1, 2, 3, 4, 5], concurrency: 2) { |n| n * 10 }
    assert_equal [10, 20, 30, 40, 50], out
  end

  def test_verify_webhook_signature
    secret = "whsec_test_123"
    body = '{"event":"job.succeeded","job_id":"job_1"}'
    ts = 1_760_000_000
    sig = OpenSSL::HMAC.hexdigest("SHA256", secret, "#{ts}.#{body}")

    assert SporkRun.verify_webhook_signature(body, "t=#{ts},v1=#{sig}", secret, now_sec: ts + 5)
    refute SporkRun.verify_webhook_signature("#{body} ", "t=#{ts},v1=#{sig}", secret, now_sec: ts + 5)
    refute SporkRun.verify_webhook_signature(body, "t=#{ts},v1=#{sig}", secret, now_sec: ts + 500)
  end
end
