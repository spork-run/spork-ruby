# frozen_string_literal: true

require_relative "../lib/spork_run"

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
  "tool" => SporkRun::Tool::IMAGE_GENERATE,
  "model" => SporkRun::FluxModel::KLEIN_4B,
  "aspect_ratio" => SporkRun::AspectRatio::R_16_9,
  "transparent_background" => true
)
raise "Expected 3 credits" unless quote["credits"] == 3
puts "2. estimate_cost: credits=#{quote["credits"]} usd=#{quote["usd"]}"

md = spork.url_to_markdown("url" => "https://example.com", "only_main_content" => true)
raise "Unexpected markdown" unless md["markdown"].to_s.downcase.include?("example domain")
puts "3. url_to_markdown: job_id=#{md["job_id"]} chars=#{md["markdown"].length}"

pdf = spork.html_to_pdf_binary("html" => "<h1>Spork Smoke Test</h1>", "format" => "A4", "store" => false)
raise "Expected %PDF-" unless pdf.data.start_with?("%PDF-")
puts "4. html_to_pdf_binary: bytes=#{pdf.data.bytesize} job_id=#{pdf.job_id}"

shot = spork.screenshot("url" => "https://example.com", "viewport_preset" => SporkRun::ViewportPreset::DESKTOP)
raise "Missing screenshot url" if shot["url"].to_s.empty?
puts "5. screenshot: job_id=#{shot["job_id"]} bytes=#{shot["output_bytes"]}"

purged = spork.delete_job(shot["job_id"])
raise "Expected purged=true" unless purged["purged"] == true
puts "6. delete_job: purged=#{purged["purged"]} r2_deleted=#{purged["r2_deleted"]}"

puts "ALL LIVE SMOKE CHECKS PASSED"
