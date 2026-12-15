terraform {
  backend "gcs" {
    bucket = "propel-ynab-rt-terraform-state"
    prefix = "main"
  }
}
