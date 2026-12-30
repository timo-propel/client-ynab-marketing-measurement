mock_provider "google" {}

variables {
  project_id              = "acme-runtime"
  region                  = "europe-west1"
  image_repository        = "acme-jobs"
  deploy_service_account  = "infra-deploy@acme-runtime.iam.gserviceaccount.com"
  job_name                = "hello"
  image                   = "europe-west1-docker.pkg.dev/acme-runtime/acme-jobs/hello@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  schedule                = "0 0 1 1 *"
  runtime_service_account = "hello-job@acme-runtime.iam.gserviceaccount.com"
  secrets = {
    API_TOKEN = {
      secret  = "shared-secret"
      version = "7"
    }
    API_TOKEN_COPY = {
      secret  = "shared-secret"
      version = "7"
    }
  }
}

run "scheduled_job_contract" {
  command = plan

  assert {
    condition     = google_cloud_run_v2_job.job.template[0].task_count == 1 && google_cloud_run_v2_job.job.template[0].parallelism == 1
    error_message = "Cloud Run must remain one task with parallelism one."
  }

  assert {
    condition     = google_cloud_run_v2_job.job.template[0].template[0].max_retries == 0 && google_cloud_run_v2_job.job.template[0].template[0].timeout == "600s"
    error_message = "Cloud Run retries and timeout changed."
  }

  assert {
    condition = (
      google_cloud_run_v2_job.job.template[0].template[0].containers[0].image == var.image &&
      google_cloud_run_v2_job.job.template[0].template[0].containers[0].resources[0].limits.cpu == "1" &&
      google_cloud_run_v2_job.job.template[0].template[0].containers[0].resources[0].limits.memory == "512Mi"
    )
    error_message = "Cloud Run image or fixed resources changed."
  }

  assert {
    condition = alltrue([
      for name in ["API_TOKEN", "API_TOKEN_COPY"] : one([
        for env in google_cloud_run_v2_job.job.template[0].template[0].containers[0].env :
        env.value_source[0].secret_key_ref[0].secret == "shared-secret" && env.value_source[0].secret_key_ref[0].version == "7"
        if env.name == name
      ])
    ])
    error_message = "Fixed secret references were not rendered exactly."
  }

  assert {
    condition     = length(google_secret_manager_secret_iam_member.runtime_access) == 1
    error_message = "Runtime secret IAM must be deduplicated by secret ID."
  }

  assert {
    condition = (
      google_cloud_scheduler_job.scheduler.paused &&
      google_cloud_scheduler_job.scheduler.schedule == "0 0 1 1 *" &&
      google_cloud_scheduler_job.scheduler.time_zone == "UTC" &&
      google_cloud_scheduler_job.scheduler.retry_config[0].retry_count == 0 &&
      google_cloud_scheduler_job.scheduler.retry_config[0].max_retry_duration == "0s"
    )
    error_message = "Scheduler must use the far-future staging cron with paused UTC zero-retry target state."
  }

  assert {
    condition = (
      google_cloud_run_v2_job.job.project == "acme-runtime" &&
      google_cloud_run_v2_job.job.location == "europe-west1" &&
      google_workflows_workflow.workflow.region == "europe-west1" &&
      google_cloud_scheduler_job.scheduler.region == "europe-west1" &&
      google_service_account.workflow.project == "acme-runtime" &&
      google_service_account_iam_member.deploy_act_as_runtime.member == "serviceAccount:infra-deploy@acme-runtime.iam.gserviceaccount.com" &&
      strcontains(google_cloud_scheduler_job.scheduler.http_target[0].uri, "/projects/acme-runtime/locations/europe-west1/workflows/hello-workflow/")
    )
    error_message = "Project, region and deploy identity inputs must reach every resource."
  }

  assert {
    condition     = google_workflows_workflow.workflow.call_log_level == "LOG_NONE"
    error_message = "Workflow call logging must remain disabled."
  }

  assert {
    condition = (
      google_service_account.workflow.account_id == "hello-wf-2cf24dba" &&
      google_service_account.scheduler.account_id == "hello-sch-2cf24dba" &&
      google_service_account.workflow.account_id != google_service_account.scheduler.account_id &&
      google_workflows_workflow.workflow.service_account != google_cloud_scheduler_job.scheduler.http_target[0].oauth_token[0].service_account_email &&
      google_cloud_run_v2_job.job.template[0].template[0].service_account == var.runtime_service_account
    )
    error_message = "Runtime, Workflow, and Scheduler identities must remain separate and collision-resistant."
  }

  assert {
    condition = (
      google_project_iam_member.workflow_observer.role == "projects/acme-runtime/roles/scheduledJobObserver" &&
      google_project_iam_member.workflow_run_state.role == "projects/acme-runtime/roles/scheduledJobRunState" &&
      google_project_iam_member.scheduler_invoker.role == "projects/acme-runtime/roles/scheduledWorkflowExecutor"
    )
    error_message = "Scheduled route custom role names changed."
  }

  assert {
    condition = (
      length(keys(one([
        for step in yamldecode(google_workflows_workflow.workflow.source_contents).main.steps :
        step.write_running.args.body.fields
        if contains(keys(step), "write_running")
      ]))) == 16 &&
      length(setsubtract(
        toset(keys(one([
          for step in yamldecode(google_workflows_workflow.workflow.source_contents).main.steps :
          step.write_running.args.body.fields
          if contains(keys(step), "write_running")
        ]))),
        toset([
          "schema_version", "run_id", "workload", "schedule", "timezone",
          "scheduled_at", "started_at", "ended_at", "status",
          "cloud_run_execution", "execution_url", "log_url", "attempt_count",
          "failure_code", "workflow_execution", "expire_at",
        ]),
      )) == 0
    )
    error_message = "write_running must contain exactly the 16 canonical run-history fields."
  }

  assert {
    condition = length(setintersection(
      toset(flatten([
        for step in yamldecode(google_workflows_workflow.workflow.source_contents).main.steps : flatten([
          for definition in values(step) : try(keys(definition.args.body.fields), [])
        ])
      ])),
      toset([
        "error", "error_message", "exception", "output", "payload",
        "provider_body", "source_rows", "credentials", "rows", "query", "query_text",
      ]),
    )) == 0
    error_message = "Firestore run-record writes contain a forbidden field."
  }

  assert {
    condition = (
      strcontains(google_workflows_workflow.workflow.source_contents, "CLOUD_RUN_JOB_FAILED") &&
      !strcontains(google_workflows_workflow.workflow.source_contents, "retry:")
    )
    error_message = "Workflow fixed failure or zero-retry contract changed."
  }

  assert {
    condition = one([
      for step in yamldecode(google_workflows_workflow.workflow.source_contents).main.steps :
      step.run_job.try.args.connector_params.timeout
      if contains(keys(step), "run_job")
    ]) > 600
    error_message = "The Workflow must wait longer than the job's own timeout."
  }
}

run "tagged_image_is_rejected" {
  command = plan

  variables {
    image = "europe-west1-docker.pkg.dev/acme-runtime/acme-jobs/hello:latest"
  }

  expect_failures = [var.image]
}

run "nonnumeric_secret_version_is_rejected" {
  command = plan

  variables {
    secrets = {
      API_TOKEN = {
        secret  = "hello-api-token"
        version = "latest"
      }
    }
  }

  expect_failures = [var.secrets]
}

run "image_from_another_project_is_rejected" {
  command = plan

  variables {
    image = "europe-west1-docker.pkg.dev/other-runtime/acme-jobs/hello@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  }

  expect_failures = [google_cloud_run_v2_job.job]
}

run "image_from_another_repository_is_rejected" {
  command = plan

  variables {
    image = "europe-west1-docker.pkg.dev/acme-runtime/other-jobs/hello@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  }

  expect_failures = [google_cloud_run_v2_job.job]
}

run "image_leaf_must_match_job_name" {
  command = plan

  variables {
    image = "europe-west1-docker.pkg.dev/acme-runtime/acme-jobs/other@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  }

  expect_failures = [google_cloud_run_v2_job.job]
}

run "runtime_account_from_another_project_is_rejected" {
  command = plan

  variables {
    runtime_service_account = "hello-job@other-runtime.iam.gserviceaccount.com"
  }

  expect_failures = [google_cloud_run_v2_job.job]
}

run "invalid_region_is_rejected" {
  command = plan

  variables {
    region = "Europe West"
  }

  expect_failures = [var.region]
}

run "secret_file_is_mounted_read_only_without_an_access_grant" {
  command = plan

  variables {
    secrets    = {}
    job_memory = "1Gi"
    secret_files = {
      salt = {
        secret     = "salt-secret"
        version    = "1"
        mount_path = "/var/run/secrets/salt"
        file_name  = "salt"
      }
    }
  }

  assert {
    condition = (
      google_cloud_run_v2_job.job.template[0].template[0].volumes[0].secret[0].secret == "salt-secret" &&
      google_cloud_run_v2_job.job.template[0].template[0].volumes[0].secret[0].items[0].version == "1" &&
      google_cloud_run_v2_job.job.template[0].template[0].volumes[0].secret[0].default_mode == 292 &&
      google_cloud_run_v2_job.job.template[0].template[0].containers[0].volume_mounts[0].mount_path == "/var/run/secrets/salt" &&
      google_cloud_run_v2_job.job.template[0].template[0].containers[0].resources[0].limits.memory == "1Gi"
    )
    error_message = "The secret file must be mounted read-only at its fixed version."
  }

  assert {
    condition     = length(google_secret_manager_secret_iam_member.runtime_access) == 0
    error_message = "The module must not grant access to secret files; the caller's policy owns that."
  }
}

run "secret_file_latest_version_is_rejected" {
  command = plan

  variables {
    secret_files = {
      salt = {
        secret     = "salt-secret"
        version    = "latest"
        mount_path = "/var/run/secrets/salt"
        file_name  = "salt"
      }
    }
  }

  expect_failures = [var.secret_files]
}
