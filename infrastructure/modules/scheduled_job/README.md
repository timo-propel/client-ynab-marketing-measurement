# scheduled_job

One scheduled data job on Google Cloud: Cloud Scheduler → Workflow → one Cloud Run job, with a metadata-only run record in Firestore. How and when to use it: the `add-scheduled-job` skill.

## Inputs

| Input | Required | Notes |
|---|---|---|
| `project_id`, `region` | yes | Runtime project and region for every resource. |
| `image_repository` | yes | Artifact Registry repository in that project and region. |
| `image` | yes | `<region>-docker.pkg.dev/<project_id>/<image_repository>/<job_name>@sha256:<digest>`; tags are refused. |
| `job_name`, `schedule` | yes | Schedule is UTC cron. |
| `runtime_service_account` | yes | Existing keyless account in `project_id`. |
| `deploy_service_account` | yes | Terraform deploy identity; gets `actAs` on this job's accounts only. |
| `secrets`, `environment` | no | Secrets by name and fixed numeric version. |
| `scheduler_paused` | no | Defaults to `true`. |
| `firestore_database` | no | Defaults to `pipeline-runs`. |

## Prerequisites in the project

The module creates the job, Workflow, Scheduler and two service accounts. It expects these to exist already, from the client's bootstrap:

- the image repository and the runtime service account;
- custom roles `scheduledJobObserver`, `scheduledJobRunState` and `scheduledWorkflowExecutor`;
- the Firestore database named in `firestore_database`.

## Client pins

The module only checks formats and that the image and runtime account belong to `project_id`. A client that must stay in one project or region pins that in its own calling module, for example:

```hcl
locals {
  runtime_project = "acme-runtime"
  runtime_region  = "europe-west1"
}

module "hello" {
  source                  = "./modules/scheduled_job"
  project_id              = local.runtime_project
  region                  = local.runtime_region
  image_repository        = "acme-jobs"
  deploy_service_account  = "infra-deploy@acme-runtime.iam.gserviceaccount.com"
  job_name                = "hello"
  image                   = "europe-west1-docker.pkg.dev/acme-runtime/acme-jobs/hello@sha256:..."
  schedule                = "0 0 1 1 *"
  runtime_service_account = "hello-job@acme-runtime.iam.gserviceaccount.com"
}
```

Tests: `terraform init -backend=false && terraform test` (mock provider, no credentials).
