# spork-run (Ruby)

Official zero-dependency Ruby SDK for [Spork API](https://spork.run) — 8 pay-as-you-go web, document, image, audio, and FLUX.2 generation tools on one prepaid credit balance.

- **Zero runtime dependencies** — Ruby 3.1+ stdlib only (`net/http`, `json`, `openssl`).
- **Drop-in HTTP transport** — pass a custom `transport:` proc for Faraday, HTTPX, proxies, or tests.
- **Safe retries** — retries `429` (honoring `Retry-After`) and `502`/`503` only on `GET` or calls with an `Idempotency-Key`.
- **Concurrency helper** — `spork.batch(items, concurrency: 8) { |item| ... }` preserves input order.
- **Zero-storage binary mode** — stream PDF, PNG, WebP, and AVIF bytes directly with `"store" => false`.

## Install

```bash
gem install spork-run
```

## Quickstart

```ruby
require "spork_run"

spork = SporkRun::Client.new(
  api_key: ENV.fetch("SPORK_API_KEY"),
  auto_idempotency_key: true
)

# Website screenshot (1 credit = $0.005)
shot = spork.screenshot(
  "url" => "https://stripe.com",
  "viewport_preset" => "desktop",
  "block_banners" => true
)
puts shot["url"]

# Zero-storage PDF invoice
pdf = spork.html_to_pdf_binary(
  "html" => "<h1>Invoice #1042</h1><p>Total: $240.00</p>",
  "format" => "A4",
  "print_background" => true,
  "store" => false
)
File.binwrite("invoice.pdf", pdf.data)
```

## File Uploads, Raw Captions & Error Helpers

- `SporkRun::Client.new(auto_idempotency_key: true)` reads `ENV["SPORK_API_KEY"]` when `api_key:` is omitted.
- Multipart uploads: `remove_background_file`, `remove_background_file_binary`, `image_transform_file`, `image_transform_file_binary`, `transcribe_file`, `transcribe_file_raw`.
- Raw SRT/VTT/text captions: `transcribe_raw` and `transcribe_file_raw` return `SporkRun::RawTextResult`.
- Queue-worker helpers on `SporkRun::ApiError`: `retryable?`, `rate_limited?`, `insufficient_credits?`.

## Verify Webhook Signatures

```ruby
ok = SporkRun.verify_webhook_signature(
  request.raw_post,
  request.headers["X-Spork-Signature"],
  ENV.fetch("SPORK_WEBHOOK_SECRET")
)
```

## Links

- Docs & API Reference: https://spork.run/docs/quickstart
- OpenAPI 3.1 Spec: https://api.spork.run/openapi.json
- MCP Server: https://spork.run/mcp
- License: MIT
