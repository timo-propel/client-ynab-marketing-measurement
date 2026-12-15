# Add a scheduled job

YNAB jobs use one fixed route: Cloud Scheduler → Workflow → one Cloud Run Job. The Workflow writes only the approved `native-run-history/v1` fields to the `pipeline-runs` Firestore database. Every layer has zero automatic retries, schedules are UTC, and Workflow call logging is off. Google provider 8.11 creates a Scheduler before pausing it, so new routes first use a valid far-future cron and are read back paused before receiving their real schedule.

1. Add the job source under `jobs/<name>/`. Keep credentials and data out of the image and logs.
2. Build the image through a reviewed, manual GitHub Actions workflow on `main`. Authentication must use the repository's GitHub OIDC provider and a keyless builder account. Record the reported immutable reference:

   ```text
   us-east4-docker.pkg.dev/propel-ynab-rt/ynab-jobs/<name>@sha256:<64 lowercase hex>
   ```

   Tags, including `latest`, are not valid runtime inputs. A rerun for the same commit must reuse and report the existing immutable commit tag rather than trying to overwrite it.
3. Create a keyless runtime service account in `infrastructure/main`. Give it only the job's required access. Do not grant the Terraform deploy account project-wide `actAs`; the module grants it only on the runtime, Workflow, and Scheduler accounts for that route. Bootstrap owns the reusable custom roles. Scheduler receives only `scheduledWorkflowExecutor`, whose sole permission is `workflows.executions.create`.
4. Instantiate `infrastructure/modules/scheduled_job` with the job name, full digest, UTC cron schedule, runtime service account, and any secrets. Secret values are never Terraform inputs. Map each environment variable to a secret name and a positive numeric version:

   ```hcl
   secrets = {
     API_TOKEN = {
       secret  = "provider-api-token"
       version = "3"
     }
   }
   ```

5. For initial creation, use `schedule = "0 0 1 1 *"` and `scheduler_paused = true`. Apply, then read back the Job, Workflow, and Scheduler; confirm no execution exists and the Scheduler is `PAUSED`.
6. While it remains paused, change the cron to the reviewed real schedule and apply the Scheduler and Workflow update together. Separately approve setting `scheduler_paused = false`. Wait for one natural scheduled run; do not use a manual run as proof. Match the Scheduler attempt, Workflow execution, Cloud Run execution, and `SUCCEEDED` Firestore record. Then set the schedule back to paused and apply that change.

Run records must contain exactly: `schema_version`, `run_id`, `workload`, `schedule`, `timezone`, `scheduled_at`, `started_at`, `ended_at`, `status`, `cloud_run_execution`, `execution_url`, `log_url`, `attempt_count`, `failure_code`, `workflow_execution`, and `expire_at`. Do not store rows, query text, credentials, payloads, or error text.

## Match a natural run from an orb

`infra-deploy` holds the bootstrap role `runRecordReader` (Firestore run records and Cloud Run executions, read-only, in `propel-ynab-rt` only; added 6 Dec 2026), so an orb can match all four layers itself. Replace `<job>` and the time:

```sh
.agents/gcp-as infra-deploy gcloud scheduler jobs describe <job>-schedule --project propel-ynab-rt --location us-east4 --format='value(state,lastAttemptTime,status)'
.agents/gcp-as infra-deploy gcloud workflows executions list <job>-workflow --project propel-ynab-rt --location us-east4 --limit 3 --format='table(name.basename(),state,startTime)'
.agents/gcp-as infra-deploy gcloud run jobs executions list --job <job> --project propel-ynab-rt --region us-east4 --limit 3
tok=$(.agents/gcp-as infra-deploy gcloud auth print-access-token)
curl -s -H "Authorization: Bearer $tok" "https://firestore.googleapis.com/v1/projects/propel-ynab-rt/databases/pipeline-runs/documents/pipeline_runs/<workflow execution ID>" \
  | jq '.fields | {status: .status.stringValue, cloud_run_execution: .cloud_run_execution.stringValue, scheduled_at, failure_code}'
```

The record's `cloud_run_execution` and `workflow_execution` must name the executions listed above, and its `status` must be `SUCCEEDED`. Job logs (`gcloud logging read`) carry only counts and fixed codes.

## Apply without leaving drift

Several job threads apply `infrastructure/main` on the same day, so an apply must never carry another job's unmerged or unreviewed change. `-target` keeps an apply to your own resources, but anything you apply that way must land on `main` too, or the next full plan rolls it back.

1. Apply only from a branch that is up to date with `main`, and only the change its pull request names.
2. If you use `-target`, merge the change you applied before you end the turn, including image pins. Never apply from a branch you are not going to merge; revert the live change instead.
3. After the merge, run a full plan of `main` without `-target` (`-lock=false` only reads):

   ```sh
   git switch main && git pull
   .agents/gcp-as infra-deploy tofu -chdir=infrastructure/main plan -lock=false -detailed-exitcode
   ```

   Exit code 0 means `main` matches what runs. Exit code 2 lists drift: if it is yours, fix `main` or the live state; if another job's resource changes, tell that job's thread instead of applying over it.
