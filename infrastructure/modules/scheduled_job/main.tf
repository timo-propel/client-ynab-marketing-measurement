locals {
  workflow_name           = "${var.job_name}-workflow"
  scheduler_name          = "${var.job_name}-schedule"
  service_account_prefix  = substr(var.job_name, 0, 14)
  service_account_hash    = substr(sha256(var.job_name), 0, 8)
  workflow_account_id     = "${local.service_account_prefix}-wf-${local.service_account_hash}"
  scheduler_account_id    = "${local.service_account_prefix}-sch-${local.service_account_hash}"
  workflow_service_email  = "${local.workflow_account_id}@${var.project_id}.iam.gserviceaccount.com"
  scheduler_service_email = "${local.scheduler_account_id}@${var.project_id}.iam.gserviceaccount.com"
  deploy_member           = "serviceAccount:${var.deploy_service_account}"
  workflow_member         = "serviceAccount:${local.workflow_service_email}"
  scheduler_member        = "serviceAccount:${local.scheduler_service_email}"
  firestore_condition     = "resource.name == 'projects/${var.project_id}/databases/${var.firestore_database}'"
  secret_ids = toset([
    for value in values(var.secrets) : value.secret
  ])
}

resource "google_service_account" "workflow" {
  project      = var.project_id
  account_id   = local.workflow_account_id
  display_name = "${var.job_name} Workflow"
  description  = "Keyless Workflow identity for the ${var.job_name} scheduled route."

  lifecycle {
    prevent_destroy = true
  }
}

resource "google_service_account" "scheduler" {
  project      = var.project_id
  account_id   = local.scheduler_account_id
  display_name = "${var.job_name} Scheduler"
  description  = "Keyless Scheduler identity for the ${var.job_name} scheduled route."

  lifecycle {
    prevent_destroy = true
  }
}

resource "google_service_account_iam_member" "deploy_act_as_runtime" {
  service_account_id = "projects/${var.project_id}/serviceAccounts/${var.runtime_service_account}"
  role               = "roles/iam.serviceAccountUser"
  member             = local.deploy_member
}

resource "google_service_account_iam_member" "deploy_act_as_workflow" {
  service_account_id = "projects/${var.project_id}/serviceAccounts/${local.workflow_service_email}"
  role               = "roles/iam.serviceAccountUser"
  member             = local.deploy_member

  depends_on = [google_service_account.workflow]
}

resource "google_service_account_iam_member" "deploy_act_as_scheduler" {
  service_account_id = "projects/${var.project_id}/serviceAccounts/${local.scheduler_service_email}"
  role               = "roles/iam.serviceAccountUser"
  member             = local.deploy_member

  depends_on = [google_service_account.scheduler]
}

resource "google_cloud_run_v2_job" "job" {
  project             = var.project_id
  location            = var.region
  name                = var.job_name
  deletion_protection = true

  template {
    task_count  = 1
    parallelism = 1

    template {
      service_account = var.runtime_service_account
      max_retries     = 0
      timeout         = "${var.job_timeout_seconds}s"

      # Read-only files for secrets that must not sit in an environment value,
      # such as the hashing salt. The caller grants access to these secrets.
      dynamic "volumes" {
        for_each = var.secret_files
        content {
          name = volumes.key
          secret {
            secret       = volumes.value.secret
            default_mode = 292 # 0444
            items {
              version = volumes.value.version
              path    = volumes.value.file_name
            }
          }
        }
      }

      containers {
        image = var.image

        resources {
          limits = {
            cpu    = "1"
            memory = var.job_memory
          }
        }

        dynamic "env" {
          for_each = var.environment
          content {
            name  = env.key
            value = env.value
          }
        }

        dynamic "volume_mounts" {
          for_each = var.secret_files
          content {
            name       = volume_mounts.key
            mount_path = volume_mounts.value.mount_path
          }
        }

        dynamic "env" {
          for_each = var.secrets
          content {
            name = env.key
            value_source {
              secret_key_ref {
                secret  = env.value.secret
                version = env.value.version
              }
            }
          }
        }
      }
    }
  }

  lifecycle {
    prevent_destroy = true
    precondition {
      condition     = can(regex("^${var.region}-docker\\.pkg\\.dev/${var.project_id}/${var.image_repository}/${var.job_name}@sha256:[0-9a-f]{64}$", var.image))
      error_message = "image must come from image_repository in project_id and region, and its leaf must exactly match job_name."
    }

    precondition {
      condition     = endswith(var.runtime_service_account, "@${var.project_id}.iam.gserviceaccount.com")
      error_message = "runtime_service_account must belong to project_id."
    }

    precondition {
      condition     = length(setintersection(toset(keys(var.environment)), toset(keys(var.secrets)))) == 0
      error_message = "An environment variable cannot be both plain text and a secret reference."
    }
  }

  depends_on = [google_service_account_iam_member.deploy_act_as_runtime]
}

resource "google_cloud_run_v2_job_iam_member" "workflow_invoker" {
  project  = var.project_id
  location = var.region
  name     = google_cloud_run_v2_job.job.name
  role     = "roles/run.invoker"
  member   = local.workflow_member

  depends_on = [google_service_account.workflow]
}

resource "google_project_iam_member" "workflow_observer" {
  project = var.project_id
  role    = "projects/${var.project_id}/roles/scheduledJobObserver"
  member  = local.workflow_member

  depends_on = [google_service_account.workflow]
}

resource "google_project_iam_member" "workflow_run_state" {
  project = var.project_id
  role    = "projects/${var.project_id}/roles/scheduledJobRunState"
  member  = local.workflow_member

  condition {
    title       = "${var.job_name}-pipeline-runs"
    description = "Restrict this Workflow to the ${var.firestore_database} database."
    expression  = local.firestore_condition
  }

  depends_on = [google_service_account.workflow]
}

resource "google_secret_manager_secret_iam_member" "runtime_access" {
  for_each = local.secret_ids

  project   = var.project_id
  secret_id = each.value
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${var.runtime_service_account}"
}

resource "google_workflows_workflow" "workflow" {
  project             = var.project_id
  region              = var.region
  name                = local.workflow_name
  description         = "Runs ${var.job_name} once and writes bounded run state."
  service_account     = local.workflow_service_email
  call_log_level      = "LOG_NONE"
  deletion_protection = true
  source_contents = templatefile("${path.module}/workflow.yaml.tftpl", {
    job_name           = var.job_name
    schedule           = var.schedule
    state_project      = var.project_id
    firestore_database = var.firestore_database
    # Above the job's own timeout, so the job, never the Workflow, decides when a run has taken too long.
    connector_timeout_seconds = var.job_timeout_seconds + 600
  })

  lifecycle {
    prevent_destroy = true
  }

  depends_on = [
    google_service_account_iam_member.deploy_act_as_workflow,
    google_cloud_run_v2_job_iam_member.workflow_invoker,
    google_project_iam_member.workflow_observer,
    google_project_iam_member.workflow_run_state,
  ]
}

resource "google_project_iam_member" "scheduler_invoker" {
  project = var.project_id
  role    = "projects/${var.project_id}/roles/scheduledWorkflowExecutor"
  member  = local.scheduler_member

  depends_on = [google_service_account.scheduler]
}

resource "google_cloud_scheduler_job" "scheduler" {
  project     = var.project_id
  region      = var.region
  name        = local.scheduler_name
  description = "UTC schedule for ${var.job_name}; new routes use a far-future cron until paused state is verified."
  schedule    = var.schedule
  time_zone   = "UTC"
  paused      = var.scheduler_paused

  retry_config {
    retry_count          = 0
    max_retry_duration   = "0s"
    min_backoff_duration = "5s"
    max_backoff_duration = "5s"
  }

  http_target {
    http_method = "POST"
    uri         = "https://workflowexecutions.googleapis.com/v1/projects/${var.project_id}/locations/${var.region}/workflows/${google_workflows_workflow.workflow.name}/executions"
    body        = base64encode("{}")
    headers = {
      "Content-Type" = "application/json"
    }

    oauth_token {
      service_account_email = local.scheduler_service_email
      scope                 = "https://www.googleapis.com/auth/cloud-platform"
    }
  }

  lifecycle {
    prevent_destroy = true
  }

  depends_on = [
    google_service_account_iam_member.deploy_act_as_scheduler,
    google_project_iam_member.scheduler_invoker,
  ]
}
