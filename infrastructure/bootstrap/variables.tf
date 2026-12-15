variable "organization_id" {
  description = "Numeric Google Cloud organization ID."
  type        = string
}

variable "billing_account_id" {
  description = "Google Cloud billing account ID (the same one Prosper uses)."
  type        = string
  sensitive   = true
}

variable "monthly_budget_dkk" {
  description = "Monthly DKK budget alert amount for each YNAB project."
  type        = number
  default     = 750

  validation {
    condition     = var.monthly_budget_dkk > 0
    error_message = "monthly_budget_dkk must be positive."
  }
}

variable "budget_email" {
  description = "Address that receives project budget alerts."
  type        = string
  default     = "timo@partnerwithpropel.com"
}

variable "github_repository" {
  description = "Exact GitHub owner/repository allowed to build job images from main."
  type        = string
  default     = "timo-propel/client-ynab-marketing-measurement"

  validation {
    condition     = var.github_repository == "timo-propel/client-ynab-marketing-measurement"
    error_message = "The GitHub workload identity must remain restricted to timo-propel/client-ynab-marketing-measurement."
  }
}

variable "amp_project_id" {
  description = "Amp project (for client-ynab-marketing-measurement) whose orbs may exchange Amp ID tokens for YNAB credentials."
  type        = string

  validation {
    condition     = can(regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", var.amp_project_id))
    error_message = "amp_project_id must be the Amp project's UUID."
  }
}

variable "amp_user_id" {
  description = "Amp user whose orb threads may exchange Amp ID tokens for YNAB credentials."
  type        = string
  default     = "user_01M8E0TK55GVBNPPG5H1KJEAE0"
}
