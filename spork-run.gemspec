# frozen_string_literal: true

require_relative "lib/spork_run/version"

Gem::Specification.new do |spec|
  spec.name = "spork-run"
  spec.version = SporkRun::VERSION
  spec.authors = ["Spork (Family Media LLC)"]
  spec.email = ["dev@spork.run"]

  spec.summary = "Zero-dependency Ruby SDK for HTML to PDF, screenshots, URL to Markdown, background removal, WebP/AVIF transforms, Whisper SRT, and FLUX.2."
  spec.description = "Pure-Ruby API client (zero runtime gems, no native extensions, no Chrome/ImageMagick/ffmpeg) for Rails and Sidekiq: website screenshots, HTML to PDF, URL to Markdown and JSON extraction, background removal, WebP/AVIF image transforms, Whisper audio transcription (SRT/VTT), and FLUX.2 image generation with safe idempotent retries, concurrency batching, and HMAC webhook verification."
  spec.homepage = "https://spork.run/sdk/ruby"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.1.0"

  spec.metadata = {
    "homepage_uri" => spec.homepage,
    "source_code_uri" => "https://github.com/spork-run/spork-ruby",
    "documentation_uri" => "https://spork.run/docs/quickstart",
    "bug_tracker_uri" => "https://github.com/spork-run/spork-ruby/issues",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir["lib/**/*.rb", "README.md", "LICENSE"]
  spec.require_paths = ["lib"]
end
