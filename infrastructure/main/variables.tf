variable "region" {
  description = "Google Cloud region for YNAB resources."
  type        = string
  default     = "us-east4"

  validation {
    condition     = var.region == "us-east4"
    error_message = "YNAB resources must remain in us-east4."
  }
}

variable "hello_image_digest" {
  description = "Immutable hello image reference reported by the GitHub build. Null until the first build."
  type        = string
  default     = "us-east4-docker.pkg.dev/propel-ynab-rt/ynab-jobs/hello@sha256:5944e7c0827b683bb805ed6a64bcc9206ac5e3f8372b31a3906246bc9fe460b3"
  nullable    = true

  validation {
    condition = var.hello_image_digest == null || can(regex(
      "^us-east4-docker\\.pkg\\.dev/propel-ynab-rt/ynab-jobs/hello@sha256:[0-9a-f]{64}$",
      var.hello_image_digest,
    ))
    error_message = "hello_image_digest must be null or the hello repository pinned to a lowercase sha256 digest."
  }
}

variable "hello_schedule" {
  description = "Far-future staging cron until the paused route is read back; then the proof schedule."
  type        = string
  default     = "0 * * * *"
}

variable "hello_schedule_enabled" {
  description = "Keep false until Timo approves one natural run."
  type        = bool
  default     = false
}
