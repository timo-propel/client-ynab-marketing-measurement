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

variable "snowflake_loader_image_digest" {
  description = "Immutable snowflake-loader image reported by the Build job image workflow. Null until the first build."
  type        = string
  default     = "us-east4-docker.pkg.dev/propel-ynab-rt/ynab-jobs/snowflake-loader@sha256:184c8dce6f48900e2a7d8fc077639d9235e2913014c44a87abc13997bd517470"
  nullable    = true

  validation {
    condition = var.snowflake_loader_image_digest == null || can(regex(
      "^us-east4-docker\\.pkg\\.dev/propel-ynab-rt/ynab-jobs/snowflake-loader@sha256:[0-9a-f]{64}$",
      var.snowflake_loader_image_digest,
    ))
    error_message = "snowflake_loader_image_digest must be null or the snowflake-loader repository pinned to a lowercase sha256 digest."
  }
}

variable "snowflake_loader_schedule" {
  description = "Daily at 04:00 UTC, before id-hashing (05:30) and dbt-build (07:00, JOB-006). Paused until JOB-005."
  type        = string
  default     = "0 4 * * *"
}

variable "snowflake_loader_schedule_enabled" {
  description = "Keep false: no schedule runs on the test user, and Cloud Run can't reach Snowflake until JOB-005."
  type        = bool
  default     = false
}

variable "snowflake_credentials_version" {
  description = "Fixed version of snowflake-loader-credentials that Timo added. Null until then."
  type        = string
  default     = null
  nullable    = true

  validation {
    condition     = var.snowflake_credentials_version == null || can(regex("^[1-9][0-9]*$", var.snowflake_credentials_version))
    error_message = "snowflake_credentials_version must be null or a positive version number; latest is forbidden."
  }
}

variable "snowflake_sync_prefix" {
  description = "Set only while loading the one-time sync's files: gs://propel-ynab-restricted-snowflake-sync/sync-<time>."
  type        = string
  default     = "gs://propel-ynab-restricted-snowflake-sync/sync-20261229T223723Z"
  nullable    = true

  validation {
    condition = var.snowflake_sync_prefix == null || can(regex(
      "^gs://propel-ynab-restricted-snowflake-sync/sync-[0-9]{8}T[0-9]{6}Z$", var.snowflake_sync_prefix,
    ))
    error_message = "snowflake_sync_prefix must be null or a sync folder in the sync bucket."
  }
}

variable "snowflake_loader_backfill" {
  description = "Manual backfill settings for snowflake-loader and id-hashing (SNOWFLAKE_TABLES, SNOWFLAKE_FROM, SNOWFLAKE_TO); empty for scheduled runs."
  type        = map(string)
  # Hash the runner sync's whole history (window ends match the sync of 29 Dec 2026); reset to {} after.
  default = { SNOWFLAKE_TABLES = "stg_amplitude_events", SNOWFLAKE_FROM = "history", SNOWFLAKE_TO = "2026-12-29" }

  validation {
    condition     = alltrue([for key in keys(var.snowflake_loader_backfill) : contains(["SNOWFLAKE_TABLES", "SNOWFLAKE_FROM", "SNOWFLAKE_TO"], key)])
    error_message = "snowflake_loader_backfill takes only SNOWFLAKE_TABLES, SNOWFLAKE_FROM and SNOWFLAKE_TO."
  }
}

variable "snowflake_sync_open" {
  description = "True until the one-time sync is written; false removes the write-only sync account (decision 10)."
  type        = bool
  default     = true
}

variable "id_hashing_image_digest" {
  description = "Immutable id-hashing image reported by the Build job image workflow. Null until the first build."
  type        = string
  default     = "us-east4-docker.pkg.dev/propel-ynab-rt/ynab-jobs/id-hashing@sha256:efb704b4a2ffff03865b1ea7920c0ae64cc9fa689b2f6c4624f734b4f656e717"
  nullable    = true

  validation {
    condition = var.id_hashing_image_digest == null || can(regex(
      "^us-east4-docker\\.pkg\\.dev/propel-ynab-rt/ynab-jobs/id-hashing@sha256:[0-9a-f]{64}$",
      var.id_hashing_image_digest,
    ))
    error_message = "id_hashing_image_digest must be null or the id-hashing repository pinned to a lowercase sha256 digest."
  }
}

variable "id_hash_salt_version" {
  description = "Fixed id-hash-salt version created by infrastructure/scripts/create_salt.sh (version 1, 17 Dec 2026)."
  type        = string
  default     = "1"
  nullable    = true

  validation {
    condition     = var.id_hash_salt_version == null || can(regex("^[1-9][0-9]*$", var.id_hash_salt_version))
    error_message = "id_hash_salt_version must be null or a positive version number; latest is forbidden."
  }
}

variable "id_hashing_schedule" {
  description = "Daily at 05:30 UTC, after snowflake-loader (04:00) and before dbt-build (07:00, JOB-006)."
  type        = string
  default     = "30 5 * * *"
}

variable "id_hashing_schedule_enabled" {
  description = "Keep false until Timo approves a natural run."
  type        = bool
  default     = false
}

variable "dbt_build_image_digest" {
  description = "Immutable dbt-build image reported by the Build job image workflow. Null until the first build."
  type        = string
  default     = "us-east4-docker.pkg.dev/propel-ynab-rt/ynab-jobs/dbt-build@sha256:92c113e4ca6d7ff496c3af908ad58442a45f2f137090126846344e31ba5ed8ef"
  nullable    = true

  validation {
    condition = var.dbt_build_image_digest == null || can(regex(
      "^us-east4-docker\\.pkg\\.dev/propel-ynab-rt/ynab-jobs/dbt-build@sha256:[0-9a-f]{64}$",
      var.dbt_build_image_digest,
    ))
    error_message = "dbt_build_image_digest must be null or the dbt-build repository pinned to a lowercase sha256 digest."
  }
}

variable "dbt_build_schedule" {
  description = "Daily at 07:00 UTC, after the loader and id-hashing (their daily times are still to be set, before 07:00). Timo approved on 26 Dec 2026 (JOB-006)."
  type        = string
  default     = "0 7 * * *"
}

variable "dbt_build_schedule_enabled" {
  description = "Keep false until Timo approves a natural run."
  type        = bool
  default     = false
}

variable "data_checks_image_digest" {
  description = "Immutable data-checks image reported by the Build job image workflow. Null until the first build."
  type        = string
  default     = "us-east4-docker.pkg.dev/propel-ynab-rt/ynab-jobs/data-checks@sha256:bbf64ddec3107aaf44b792fa8fafc889167029923100a4287bc64eb6125e5ede"
  nullable    = true

  validation {
    condition = var.data_checks_image_digest == null || can(regex(
      "^us-east4-docker\\.pkg\\.dev/propel-ynab-rt/ynab-jobs/data-checks@sha256:[0-9a-f]{64}$",
      var.data_checks_image_digest,
    ))
    error_message = "data_checks_image_digest must be null or the data-checks repository pinned to a lowercase sha256 digest."
  }
}

variable "data_checks_schedule" {
  description = "Far-future staging cron until the paused route is read back; then a time after the loads."
  type        = string
  default     = "0 0 1 1 *"
}

variable "data_checks_schedule_enabled" {
  description = "Keep false until Timo approves a natural run."
  type        = bool
  default     = false
}
