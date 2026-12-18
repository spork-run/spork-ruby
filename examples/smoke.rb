# frozen_string_literal: true

require "base64"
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

shot = spork.screenshot(url: "https://example.com", viewport_preset: SporkRun::ViewportPreset::DESKTOP)
raise "Missing screenshot url" if shot["url"].to_s.empty?
puts "8. screenshot: job_id=#{shot["job_id"]} bytes=#{shot["output_bytes"]}"

purged = spork.delete_job(shot["job_id"])
raise "Expected purged=true" unless purged["purged"] == true
puts "9. delete_job: purged=#{purged["purged"]} r2_deleted=#{purged["r2_deleted"]}"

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
