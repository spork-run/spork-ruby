# frozen_string_literal: true
# Generated from OpenAPI 0.8.0 (071b9ec9fb9e). Do not edit manually.

module SporkRun
  API_VERSION = "0.8.0"
  DEFAULT_BASE_URL = "https://api.spork.run"

  module Endpoints
    BALANCE = "/v1/balance"
    ESTIMATE = "/v1/estimate"
    JOBS = "/v1/jobs"
    USAGE = "/v1/usage"
    BILLING_PACKS = "/v1/billing/packs"
    BILLING_CHECKOUT = "/v1/billing/checkout"
    BILLING_PORTAL = "/v1/billing/portal"
    BILLING_SUBSCRIPTIONS = "/v1/billing/subscriptions"
    ACCOUNT_EXPORT = "/v1/account/export"
    BG_REMOVE = "/v1/bg-remove"
    IMAGE = "/v1/image"
    PDF = "/v1/pdf"
    SCREENSHOT = "/v1/screenshot"
    MARKDOWN = "/v1/markdown"
    EXTRACT = "/v1/extract"
    TRANSCRIBE = "/v1/transcribe"
    IMAGE_GENERATE = "/v1/image-generate"
    WEBHOOK_SECRET = "/v1/webhooks/secret"
    WEBHOOK_SECRET_ROTATE = "/v1/webhooks/secret/rotate"
    WEBHOOK_TEST = "/v1/webhooks/test"
    WEBHOOK_DELIVERIES = "/v1/webhooks/deliveries"
  end

  module Tool
    BG_REMOVE = "bg_remove"
    IMAGE_TRANSFORM = "image_transform"
    HTML_TO_PDF = "html_to_pdf"
    SCREENSHOT = "screenshot"
    URL_TO_MARKDOWN = "url_to_markdown"
    URL_TO_JSON = "url_to_json"
    TRANSCRIBE = "transcribe"
    IMAGE_GENERATE = "image_generate"
  end

  module JobStatus
    RUNNING = "running"
    SUCCEEDED = "succeeded"
    FAILED = "failed"
    EXPIRED = "expired"
  end

  module FluxModel
    KLEIN_4B = "klein-4b"
    KLEIN_9B = "klein-9b"
    DEV = "dev"
  end

  module AspectRatio
    R_1_1 = "1:1"
    R_16_9 = "16:9"
    R_9_16 = "9:16"
    R_4_3 = "4:3"
    R_3_4 = "3:4"
    R_3_2 = "3:2"
    R_2_3 = "2:3"
    R_4_5 = "4:5"
    R_5_4 = "5:4"
    R_21_9 = "21:9"
  end

  module ImageResolution
    STANDARD = "standard"
    HD = "hd"
  end

  module ViewportPreset
    DESKTOP = "desktop"
    TABLET = "tablet"
    MOBILE = "mobile"
  end

  module ImageFormat
    PNG = "png"
    JPEG = "jpeg"
    WEBP = "webp"
    AVIF = "avif"
  end

  module ScreenshotType
    PNG = "png"
    JPEG = "jpeg"
    WEBP = "webp"
  end

  module FitMode
    SCALE_DOWN = "scale-down"
    CONTAIN = "contain"
    COVER = "cover"
    CROP = "crop"
    PAD = "pad"
    SCALE_UP = "scale-up"
  end

  module WatermarkPosition
    TOP_LEFT = "top-left"
    TOP_RIGHT = "top-right"
    BOTTOM_LEFT = "bottom-left"
    BOTTOM_RIGHT = "bottom-right"
    CENTER = "center"
    TILE = "tile"
  end

  module WaitUntil
    LOAD = "load"
    DOMCONTENTLOADED = "domcontentloaded"
    NETWORKIDLE0 = "networkidle0"
    NETWORKIDLE2 = "networkidle2"
  end

  module MediaType
    SCREEN = "screen"
    PRINT = "print"
  end

  module MarkdownSource
    AUTO = "auto"
    PAGE = "page"
    DOCUMENT = "document"
  end

  module TranscribeTask
    TRANSCRIBE = "transcribe"
    TRANSLATE = "translate"
  end

  module TranscribeTimestamps
    NONE = "none"
    SEGMENT = "segment"
    WORD = "word"
  end

  module TranscribeFormat
    JSON = "json"
    TEXT = "text"
    SRT = "srt"
    VTT = "vtt"
  end

  module WebhookFormat
    AUTO = "auto"
    SPORK = "spork"
    SLACK = "slack"
    DISCORD = "discord"
    TELEGRAM = "telegram"
    TEAMS = "teams"
    GOOGLE_CHAT = "google_chat"
    MATTERMOST = "mattermost"
    NTFY = "ntfy"
  end

end
