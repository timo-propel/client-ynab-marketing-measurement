locals {
  jobs_repository_id = "ynab-jobs"
  github_builder     = "github-image-builder@${local.project_ids.runtime}.iam.gserviceaccount.com"
}

resource "google_artifact_registry_repository" "jobs" {
  project         = local.project_ids.runtime
  location        = var.region
  repository_id   = local.jobs_repository_id
  description     = "Immutable container images for YNAB scheduled jobs."
  format          = "DOCKER"
  deletion_policy = "PREVENT"

  docker_config {
    immutable_tags = true
  }

  lifecycle {
    prevent_destroy = true
  }

  depends_on = [google_project_service.required]
}

resource "google_artifact_registry_repository_iam_member" "github_builder" {
  project    = google_artifact_registry_repository.jobs.project
  location   = google_artifact_registry_repository.jobs.location
  repository = google_artifact_registry_repository.jobs.repository_id
  role       = "roles/artifactregistry.writer"
  member     = "serviceAccount:${local.github_builder}"
}

# Cloud Run requires the identity that creates or updates a job to read its image.
resource "google_artifact_registry_repository_iam_member" "deploy_reader" {
  project    = google_artifact_registry_repository.jobs.project
  location   = google_artifact_registry_repository.jobs.location
  repository = google_artifact_registry_repository.jobs.repository_id
  role       = "roles/artifactregistry.reader"
  member     = "serviceAccount:${local.deploy_service_account}"
}

resource "google_firestore_database" "pipeline_runs" {
  project                 = local.project_ids.runtime
  name                    = "pipeline-runs"
  location_id             = var.region
  type                    = "FIRESTORE_NATIVE"
  delete_protection_state = "DELETE_PROTECTION_ENABLED"
  deletion_policy         = "ABANDON"

  lifecycle {
    prevent_destroy = true
  }

  depends_on = [google_project_service.required]
}

resource "google_firestore_field" "pipeline_runs_expire_at" {
  project         = local.project_ids.runtime
  database        = google_firestore_database.pipeline_runs.name
  collection      = "pipeline_runs"
  field           = "expire_at"
  deletion_policy = "ABANDON"

  ttl_config {}

  lifecycle {
    prevent_destroy = true
  }
}

resource "google_service_account" "hello" {
  count = var.hello_image_digest != null ? 1 : 0

  project      = local.project_ids.runtime
  account_id   = "hello-job"
  display_name = "YNAB hello job"
  description  = "Keyless runtime identity for the hello proof job."
}

module "hello_scheduled_job" {
  count  = var.hello_image_digest != null ? 1 : 0
  source = "../modules/scheduled_job"

  project_id              = local.project_ids.runtime
  region                  = var.region
  image_repository        = local.jobs_repository_id
  deploy_service_account  = local.deploy_service_account
  job_name                = "hello"
  image                   = var.hello_image_digest
  schedule                = var.hello_schedule
  runtime_service_account = google_service_account.hello[0].email
  scheduler_paused        = !var.hello_schedule_enabled
  environment = {
    YNAB_JOB = "hello"
  }

  depends_on = [
    google_artifact_registry_repository.jobs,
    google_firestore_field.pipeline_runs_expire_at,
  ]
}
