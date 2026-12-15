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
  region = "us-east4"
}

provider "google" {
  alias                 = "budgets"
  region                = "us-east4"
  billing_project       = "propel-ynab-rt"
  user_project_override = true
}

# The Org Policy API needs a quota project with user credentials; bill it to
# analytics, which this root creates with orgpolicy.googleapis.com enabled.
provider "google" {
  alias                 = "orgpolicy"
  region                = "us-east4"
  billing_project       = "propel-ynab-analytics"
  user_project_override = true
}
