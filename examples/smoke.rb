# frozen_string_literal: true

require "base64"
require "json"
require "net/http"
require "socket"
require "uri"
require_relative "../lib/spork-run"

TINY_PNG = Base64.decode64(
  "iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAEUlEQVR4nGP4/8gLK2IYWhIAZDKKwbLgKiQAAAAASUVORK5CYII="
)

api_key = ENV["SPORK_API_KEY"]
if api_key.nil? || api_key.empty?
  warn "Set SPORK_API_KEY to run the live smoke test."
  exit 1
end

spork = SporkRun::Client.new(api_key: api_key, auto_idempotency_key: true)

bal = spork.get_balance
raise "Missing account_id" if bal["account_id"].to_s.empty?
puts "1. get_balance: tier=#{bal["tier"]} credits=#{bal["total_available_credits"]}"

quote = spork.estimate_cost(
  tool: SporkRun::Tool::IMAGE_GENERATE,
  model: SporkRun::FluxModel::KLEIN_4B,
  aspect_ratio: SporkRun::AspectRatio::R_16_9,
  transparent_background: true
)
raise "Expected 3 credits" unless quote["credits"] == 3
puts "2. estimate_cost: credits=#{quote["credits"]} usd=#{quote["usd"]}"

batch_tools = [SporkRun::Tool::SCREENSHOT, SporkRun::Tool::HTML_TO_PDF, SporkRun::Tool::URL_TO_MARKDOWN]
settled = spork.batch_settled(batch_tools, concurrency: 3) { |t| spork.estimate_cost(tool: t) }
raise "Expected 3 fulfilled batch results" unless settled.length == 3 && settled.all? { |r| r[:ok] && r[:value]["credits"] == 1 }
puts "3. batch_settled (3 concurrent estimates): ok"

saw_404 = false
begin
  spork.get_job("job_ci_nonexistent_000")
rescue SporkRun::ApiError => e
  raise "Expected non-retryable 404, got #{e.status}" unless e.status == 404 && !e.retryable?
  saw_404 = true
end
raise "Expected 404 error" unless saw_404
puts "4. get_job 404 error decoding: ok"

idem_key = SporkRun::Client.new_idempotency_key
md1 = spork.url_to_markdown(url: "https://example.com", only_main_content: true, idempotency_key: idem_key)
raise "Unexpected markdown" unless md1["markdown"].to_s.downcase.include?("example domain")
md2 = spork.url_to_markdown(url: "https://example.com", only_main_content: true, idempotency_key: idem_key)
raise "Idempotency replay mismatch" unless md2["job_id"] == md1["job_id"]
puts "5. url_to_markdown + live Idempotency-Key replay: job_id=#{md1["job_id"]} chars=#{md1["markdown"].length}"

pdf = spork.html_to_pdf_binary(html: "<h1>Spork Smoke Test</h1>", format: "A4", store: false)
raise "Expected %PDF-" unless pdf.data.start_with?("%PDF-")
puts "6. html_to_pdf_binary: bytes=#{pdf.data.bytesize} job_id=#{pdf.job_id}"

webp = spork.image_transform_file_binary(
  TINY_PNG,
  filename: "tiny.png",
  content_type: "image/png",
  params: { width: 16, height: 16, format: "webp", store: false }
)
raise "Expected RIFF/WEBP output" unless webp.data.byteslice(0, 4) == "RIFF" && webp.data.byteslice(8, 4) == "WEBP"
puts "7. image_transform_file_binary (live multipart -> WebP): bytes=#{webp.data.bytesize} job_id=#{webp.job_id}"

webhook_public_url = ENV["SPORK_WEBHOOK_PUBLIC_URL"].to_s.strip
webhook_listen_port = ENV["SPORK_WEBHOOK_LISTEN_PORT"].to_i
webhook_secret = ENV["SPORK_WEBHOOK_SECRET"].to_s.strip

wh_server = nil
wh_thread = nil
wh_queue = Queue.new

if !webhook_public_url.empty? && webhook_listen_port > 0
  wh_server = TCPServer.new("127.0.0.1", webhook_listen_port)
  wh_thread = Thread.new do
    loop do
      sock = begin
        wh_server.accept
      rescue IOError
        break
      end
      begin
        req_line = sock.gets("\r\n")
        next unless req_line

        method, path = req_line.split(" ", 3)
        hdrs = {}
        while (line = sock.gets("\r\n")) && line != "\r\n"
          k, v = line.split(":", 2)
          hdrs[k.strip.downcase] = v.to_s.strip if k
        end
        clen = hdrs["content-length"].to_i
        body = clen > 0 ? sock.read(clen).to_s.b : "".b
        if method == "GET" && path == "/health"
          sock.write("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok")
        elsif method == "POST" && path == "/webhook"
          sock.write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 11\r\nConnection: close\r\n\r\n{\"ok\":true}")
          wh_queue.push({ raw_body: body, headers: hdrs })
        else
          sock.write("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        end
      ensure
        sock.close rescue nil
      end
    end
  end

  health_uri = URI.parse(webhook_public_url)
  health_uri.path = "/health"
  ready = false
  25.times do
    begin
      res = Net::HTTP.start(health_uri.host, health_uri.port, use_ssl: health_uri.scheme == "https", open_timeout: 3, read_timeout: 3) do |http|
        http.get(health_uri.request_uri)
      end
      if res.code == "200" && res.body == "ok"
        ready = true
        break
      end
    rescue StandardError
      nil
    end
    sleep 1
  end
  raise "Quick Tunnel did not become reachable at #{health_uri}" unless ready
end

begin
  shot_args = { url: "https://example.com", viewport_preset: SporkRun::ViewportPreset::DESKTOP }
  shot_args[:webhook_url] = webhook_public_url if wh_server
  shot = spork.screenshot(**shot_args)
  raise "Missing screenshot url" if shot["url"].to_s.empty?
  puts "8. screenshot: job_id=#{shot["job_id"]} bytes=#{shot["output_bytes"]}"

  if wh_server
    received = nil
    60.times do
      begin
        received = wh_queue.pop(true)
        break
      rescue ThreadError
        sleep 0.25
      end
    end
    raise "Timed out waiting for live webhook POST" unless received

    hdrs = received[:headers]
    raw_body = received[:raw_body]
    raise "Legacy X-Spork-Signature must not be sent" if hdrs.key?("x-spork-signature")

    wh_id = hdrs["webhook-id"].to_s
    wh_ts = hdrs["webhook-timestamp"].to_s
    wh_sig = hdrs["webhook-signature"].to_s
    raise "Unexpected Standard Webhooks headers: #{hdrs}" unless !wh_id.empty? && /\A\d+\z/.match?(wh_ts) && /\Av1,[A-Za-z0-9+\/]{43}=\z/.match?(wh_sig)

    evt = if !webhook_secret.empty?
            SporkRun.parse_webhook_event(raw_body, hdrs, webhook_secret)
          else
            JSON.parse(raw_body.force_encoding("UTF-8"))
          end
    raise "Unexpected live webhook payload: #{evt}" unless evt["event"] == "job.succeeded" && evt["id"] == wh_id && evt.dig("data", "job_id") == shot["job_id"]
    puts "8b. live Standard Webhooks delivery verified: webhook_id=#{wh_id} job_id=#{shot["job_id"]}"
  end

  purged = spork.delete_job(shot["job_id"])
  raise "Expected purged=true" unless purged["purged"] == true
  puts "9. delete_job: purged=#{purged["purged"]} r2_deleted=#{purged["r2_deleted"]}"
ensure
  wh_server&.close rescue nil
  wh_thread&.join(1)
end

cutout = spork.remove_background_binary(
  image_url: "https://spork.run/samples/lamp.jpg",
  store: false
)
raise "Expected PNG cutout bytes" unless cutout.data.byteslice(0, 4) == "\x89PNG".b
puts "10. remove_background_binary: bytes=#{cutout.data.bytesize} job_id=#{cutout.job_id}"

srt = spork.transcribe_raw(
  audio_url: "https://spork.run/samples/jfk-moon.mp3",
  response_format: "srt"
)
raise "Expected SRT timestamps" unless srt.text.include?("-->")
puts "11. transcribe_raw (SRT): chars=#{srt.text.length} job_id=#{srt.job_id}"

extracted = spork.url_to_json(
  url: "https://example.com",
  schema: { "type" => "object", "properties" => { "title" => { "type" => "string" } }, "required" => ["title"] }
)
raise "Expected structured JSON data" unless extracted["data"].is_a?(Hash)
puts "12. url_to_json: job_id=#{extracted["job_id"]} data=#{extracted["data"]}"

if bal["tier"] != "free"
  gen = spork.generate_image_binary(
    prompt: "minimalist yellow spork icon on white background",
    model: SporkRun::FluxModel::KLEIN_4B,
    aspect_ratio: SporkRun::AspectRatio::R_1_1,
    store: false
  )
  raise "Expected FLUX.2 image bytes" unless gen.data.bytesize > 500
  puts "13. generate_image_binary (FLUX.2): bytes=#{gen.data.bytesize} job_id=#{gen.job_id}"
else
  puts "13. generate_image_binary (FLUX.2): skipped on tier=free"
end

puts "ALL LIVE SMOKE CHECKS PASSED"
