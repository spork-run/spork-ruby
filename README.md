# spork-run (Ruby)

[![CI](https://github.com/spork-run/spork-ruby/actions/workflows/ci.yml/badge.svg)](https://github.com/spork-run/spork-ruby/actions/workflows/ci.yml)
[![Gem Version](https://img.shields.io/gem/v/spork-run?color=2557d6)](https://rubygems.org/gems/spork-run)
[![Zero Dependencies](https://img.shields.io/badge/runtime%20gems-0-2557d6.svg)](https://spork.run/sdk/ruby)
[![Ruby 3.1+](https://img.shields.io/badge/ruby-3.1%2B%20%C2%B7%20pure%20stdlib-141413.svg)](https://spork.run/sdk/ruby)
[![License: MIT](https://img.shields.io/badge/license-MIT-16a34a.svg)](./LICENSE)

<p>
  <a href="https://spork.run/sdk/ruby">
    <img src="https://spork.run/og/sdk-ruby.png" alt="Spork Ruby SDK (spork-run)" width="720" />
  </a>
</p>

Pure-Ruby, zero-dependency SDK for the [Spork API](https://spork.run): **HTML to PDF**, **website screenshots**, **URL to Markdown and JSON extraction**, **background removal**, **WebP/AVIF image transforms**, **Whisper audio transcription (SRT/VTT)**, and **FLUX.2 image generation** on one prepaid credit balance.

Zero runtime gems and no native extensions (no `ext/`, `rmagick`, `libvips`, `grover`, `wicked_pdf`, or `ffmpeg`). Thread-safe with explicit timeouts for Rails, ActiveStorage, and multi-threaded Sidekiq workers.

- **Zero runtime dependencies**: Ruby 3.1+ stdlib only (`net/http`, `json`, `openssl`). Auto-loads via Bundler (`gem "spork-run"`).
- **Idiomatic Ruby 3 kwargs**: Accepts keyword arguments (`url: "..."`) or string/symbol hashes, plus `Pathname`, `IO`/`StringIO`, or raw bytes for file uploads.
- **Drop-in HTTP transport**: Pass a custom `transport:` proc for Faraday, HTTPX, proxies, or tests.
- **Safe retries**: Retries `429` (numeric and HTTP-date `Retry-After` up to 30s), `502`/`503`/`504`, and socket/timeout errors with jitter, only on `GET` or calls with an `Idempotency-Key`.
- **Bounded concurrency**: `spork.batch` (fail-fast) and `spork.batch_settled` (partial results preserved) preserve input order.

## Install

```bash
gem install spork-run
```

Or in your `Gemfile`:

```ruby
gem "spork-run"
```

Published on [RubyGems](https://rubygems.org/gems/spork-run) · Full docs at [spork.run/sdk/ruby](https://spork.run/sdk/ruby)

## Quickstart

```ruby
require "spork-run"

# Reads ENV["SPORK_API_KEY"] automatically when api_key: is omitted
spork = SporkRun::Client.new(auto_idempotency_key: true)

# Website screenshot (1 credit = $0.005)
shot = spork.screenshot(
  url: "https://stripe.com",
  viewport_preset: "desktop",
  block_banners: true
)
puts shot["url"]

# Zero-storage PDF invoice
pdf = spork.html_to_pdf_binary(
  html: "<h1>Invoice #1042</h1><p>Total: $240.00</p>",
  format: "A4",
  print_background: true,
  store: false
)
File.binwrite("invoice.pdf", pdf.data)
```

## File Uploads, Batching & Error Helpers

```ruby
require "pathname"

# Multipart upload accepts Pathname, IO/File/StringIO, or binary String
cutout = spork.remove_background_file_binary(Pathname("product.jpg"), params: { crop: true, store: false })
srt = spork.transcribe_file_raw(Pathname("clip.mp3"), params: { response_format: "srt" })

# Rails uploads (ActionDispatch::Http::UploadedFile) keep their original filename and MIME type
cutout = spork.remove_background_file(params[:photo])

# Second files (bg_image_file, watermark_file) go in params as a Pathname or IO
branded = spork.image_transform_file_binary(Pathname("hero.jpg"), params: { watermark_file: Pathname("logo.png"), watermark_position: "bottom-right" })
branded.credits_remaining # from X-Credits-Remaining; branded.idempotent_replayed is true on an Idempotency-Key replay

# Preserve partial results across concurrent calls
results = spork.batch_settled(urls, concurrency: 8) { |u| spork.url_to_markdown(url: u, only_main_content: true) }
```

- **Exception hierarchy**: `SporkRun::Error` base class, `SporkRun::TransportError` for network/timeout failures, and `SporkRun::ApiError` with `retryable?`, `rate_limited?`, `insufficient_credits?`, and `raw_body`.

## Verify Webhook Signatures

```ruby
# Verifies Standard Webhooks headers (webhook-id, webhook-timestamp, webhook-signature)
event = SporkRun.parse_webhook_event(
  request.raw_post,
  request.headers,
  ENV.fetch("SPORK_WEBHOOK_SECRET")
)
```

## All 8 Tools & Helpers

| Capability | Methods | Endpoint | Cost |
| :--- | :--- | :--- | :--- |
| Website screenshots | `screenshot`, `screenshot_binary` | `POST /v1/screenshot` | 1 credit ($0.005) |
| URL & document to Markdown (RAG) | `url_to_markdown` | `POST /v1/markdown` | 1 credit ($0.005) |
| Structured JSON extraction | `url_to_json` | `POST /v1/extract` | 5 credits ($0.025) |
| HTML / URL to PDF invoices | `html_to_pdf`, `html_to_pdf_binary` | `POST /v1/pdf` | 1 credit ($0.005) |
| Background removal (BiRefNet) | `remove_background`, `remove_background_binary`, `remove_background_file`, `remove_background_file_binary` | `POST /v1/bg-remove` | 1 credit ($0.005) |
| Image transform, WebP/AVIF & 2x upscale | `image_transform`, `image_transform_binary`, `image_transform_file`, `image_transform_file_binary` | `POST /v1/image` | 1 credit ($0.005) |
| Audio transcription (Whisper, SRT/VTT) | `transcribe`, `transcribe_raw`, `transcribe_file`, `transcribe_file_raw` | `POST /v1/transcribe` | 1 credit/min ($0.30/hr) |
| FLUX.2 image generation & editing | `generate_image`, `generate_image_binary` | `POST /v1/image-generate` | from 2 credits ($0.01) |

Account, jobs & webhooks (0 credits): `get_balance`, `estimate_cost`, `list_jobs`, `get_job`, `delete_job`, `download_job`, `get_usage`, `get_billing_packs`, `list_billing_subscriptions`, `create_billing_checkout`, `create_billing_portal`, `export_account_data`, `get_webhook_secret`, `rotate_webhook_secret`, `test_webhook`, `list_webhook_deliveries`.

## Security & Supply Chain

- **Zero runtime gems & plain source**: Pure Ruby stdlib only, MFA enforced (`rubygems_mfa_required = true`), no native extensions, and no telemetry.
- **Safe defaults**: Refuses automatic `3xx` redirects so `Authorization` headers never leak cross-origin; `#inspect` redacts API keys from logs.
- **Verified releases**: Published from public GitHub Actions via RubyGems OIDC Trusted Publishing. See [SECURITY.md](https://github.com/spork-run/.github/blob/main/SECURITY.md).

## Links

- Ruby SDK Guide: https://spork.run/sdk/ruby
- Docs & Quickstart: https://spork.run/docs/quickstart
- Pricing: https://spork.run/pricing
- OpenAPI 3.1 Spec: https://api.spork.run/openapi.json
- MCP Server for AI Agents: https://spork.run/mcp
- License: MIT
