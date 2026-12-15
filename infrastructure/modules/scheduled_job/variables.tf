variable "project_id" {
  description = "Runtime Google Cloud project. Clients that must stay in one project pin it in their own calling module."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "project_id must be a valid Google Cloud project ID."
  }
}

variable "region" {
  description = "Runtime region for the job, Workflow, Scheduler and image repository."
  type        = string

  validation {
    condition     = can(regex("^[a-z]+-[a-z]+[0-9]+$", var.region))
    error_message = "region must be a Google Cloud region such as europe-west1."
  }
}

variable "image_repository" {
  description = "Artifact Registry repository in project_id and region that holds job images."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,62}$", var.image_repository))
    error_message = "image_repository must be a valid Artifact Registry repository name."
  }
}

variable "job_name" {
  description = "Cloud Run Job name and image repository leaf."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,52}$", var.job_name))
    error_message = "job_name must be a valid lowercase Cloud Run Job name."
  }
}

variable "image" {
  description = "Full immutable Artifact Registry image reference: <region>-docker.pkg.dev/<project_id>/<image_repository>/<job_name>@sha256:<digest>."
  type        = string

  validation {
    condition     = can(regex("^[a-z]+-[a-z]+[0-9]+-docker\\.pkg\\.dev/[a-z][a-z0-9-]{4,28}[a-z0-9]/[a-z][a-z0-9-]{0,62}/[a-z][a-z0-9-]{0,52}@sha256:[0-9a-f]{64}$", var.image))
    error_message = "image must be a full Artifact Registry reference pinned to a lowercase sha256 digest; tags and latest are forbidden."
  }
}

variable "schedule" {
  description = "UTC cron schedule."
  type        = string

  validation {
    condition     = length(trimspace(var.schedule)) > 0
    error_message = "schedule must not be empty."
  }
}

variable "runtime_service_account" {
  description = "Existing keyless service account attached to the Cloud Run Job."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]@[a-z][a-z0-9-]{4,28}[a-z0-9]\\.iam\\.gserviceaccount\\.com$", var.runtime_service_account))
    error_message = "runtime_service_account must be a user-managed service account email."
  }
}

variable "secrets" {
  description = "Environment variables mapped to fixed Secret Manager versions."
  type = map(object({
    secret  = string
    version = string
  }))
  default = {}

  validation {
    condition = alltrue([
      for value in values(var.secrets) :
      can(regex("^[a-zA-Z0-9_-]+$", value.secret)) && can(regex("^[1-9][0-9]*$", value.version))
    ])
    error_message = "Every secret must name a secret and a positive numeric version; latest is forbidden."
  }
}

variable "environment" {
  description = "Non-secret environment variables for the job."
  type        = map(string)
  default     = {}
}

variable "job_timeout_seconds" {
  description = "Cloud Run task timeout. Runs that exceed it fail; there are no retries."
  type        = number
  default     = 600

  validation {
    condition     = var.job_timeout_seconds >= 60 && var.job_timeout_seconds <= 86400 && floor(var.job_timeout_seconds) == var.job_timeout_seconds
    error_message = "job_timeout_seconds must be a whole number of seconds from 60 to 86400."
  }
}

variable "job_memory" {
  description = "Cloud Run task memory limit."
  type        = string
  default     = "512Mi"

  validation {
    condition     = contains(["512Mi", "1Gi", "2Gi", "4Gi"], var.job_memory)
    error_message = "job_memory must be one of 512Mi, 1Gi, 2Gi or 4Gi."
  }
}

variable "secret_files" {
  description = "Secret Manager versions mounted as read-only files, keyed by volume name. Unlike secrets, the module grants no access to these; the caller's secret IAM policy does."
  type = map(object({
    secret     = string
    version    = string
    mount_path = string
    file_name  = string
  }))
  default = {}

  validation {
    condition = alltrue([
      for name, value in var.secret_files :
      can(regex("^[a-z][a-z0-9-]*$", name)) &&
      can(regex("^[a-zA-Z0-9_-]+$", value.secret)) &&
      can(regex("^[1-9][0-9]*$", value.version)) &&
      can(regex("^/[A-Za-z0-9._/-]*[A-Za-z0-9._-]$", value.mount_path)) &&
      can(regex("^[A-Za-z0-9._-]+$", value.file_name))
    ])
    error_message = "Every secret file needs a lowercase volume name, a secret name, a positive numeric version (latest is forbidden), an absolute mount path and a plain file name."
  }
}

variable "scheduler_paused" {
  description = "Target Scheduler state. Because provider creation pauses only after create, new routes must also use a valid far-future staging cron."
  type        = bool
  default     = true
}

variable "deploy_service_account" {
  description = "Terraform deploy identity granted actAs only on this route's three service accounts."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]@[a-z][a-z0-9-]{4,28}[a-z0-9]\\.iam\\.gserviceaccount\\.com$", var.deploy_service_account))
    error_message = "deploy_service_account must be a user-managed service account email."
  }
}

variable "firestore_database" {
  description = "Named Firestore database for bounded pipeline run records."
  type        = string
  default     = "pipeline-runs"
}
