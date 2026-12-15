terraform {
  required_version = ">= 1.8.0"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "= 8.11.0"
    }
  }
}

provider "google" {
  region                = var.region
  billing_project       = "propel-ynab-analytics"
  user_project_override = true
}
