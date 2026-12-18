# frozen_string_literal: true

require_relative "lib/spork_run/version"

Gem::Specification.new do |spec|
  spec.name = "spork-run"
  spec.version = SporkRun::VERSION
  spec.authors = ["Spork (Family Media LLC)"]
  spec.email = ["dev@spork.run"]

  spec.summary = "Zero-dependency Ruby SDK for the Spork API."
  spec.description = "Call Spork's 8 web, document, image, audio, and FLUX.2 generation APIs from Ruby with zero runtime dependencies, safe idempotent retries, concurrency batching, and HMAC webhook verification."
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
