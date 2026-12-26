# The scheduled dbt build (JOB-006, JOB-010) and the data checks producer
# (JOB-004, JOB-010), both created paused (Timo, 26 Dec 2026).

module "dbt_build_scheduled_job" {
  count  = var.dbt_build_image_digest != null ? 1 : 0
  source = "../modules/scheduled_job"

  project_id              = local.project_ids.runtime
  region                  = var.region
  image_repository        = local.jobs_repository_id
  deploy_service_account  = local.deploy_service_account
  job_name                = "dbt-build"
  image                   = var.dbt_build_image_digest
  schedule                = var.dbt_build_schedule
  runtime_service_account = google_service_account.jobs["dbt"].email
  scheduler_paused        = !var.dbt_build_schedule_enabled
  job_timeout_seconds     = 7200
  job_memory              = "2Gi"

  depends_on = [
    google_artifact_registry_repository.jobs,
    google_firestore_field.pipeline_runs_expire_at,
  ]
}

# Reads table metadata in analytics and one MAX(date) per spend table. It has
# no access to restricted datasets, so their entries report unknown.
module "data_checks_scheduled_job" {
  count  = var.data_checks_image_digest != null ? 1 : 0
  source = "../modules/scheduled_job"

  project_id              = local.project_ids.runtime
  region                  = var.region
  image_repository        = local.jobs_repository_id
  deploy_service_account  = local.deploy_service_account
  job_name                = "data-checks"
  image                   = var.data_checks_image_digest
  schedule                = var.data_checks_schedule
  runtime_service_account = google_service_account.jobs["data-checks"].email
  scheduler_paused        = !var.data_checks_schedule_enabled

  depends_on = [
    google_artifact_registry_repository.jobs,
    google_firestore_field.pipeline_runs_expire_at,
  ]
}
