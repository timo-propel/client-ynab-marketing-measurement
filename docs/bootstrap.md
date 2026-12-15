# Run the one-time bootstrap

This is the only manual Google Cloud setup, run by Timo once. Everything after it is Terraform in `infrastructure/main`, applied from Amp orbs as `infra-deploy`. Run it only after the region and project IDs in `docs/decisions.md` are agreed: both are fixed once the projects exist.

You need OpenTofu 1.8+ (or Terraform), the gcloud CLI, the organisation ID, the billing account ID (the same as Prosper's), the Amp project ID of this repo (`e5e2716f-1935-4dd0-b989-d938ab559245`, `propel-data/client-ynab-marketing-measurement`), and an account that can create folders and projects, link billing, set folder org policies and create IAM deny policies.

**Check billing quota first.** A billing account links about 5 projects by default. Prosper and Propel Data already use 3 each on the same account, so this setup's 3 projects most likely need more. Request more at https://support.google.com/code/contact/billing_quota_increase if needed (usually about two business days).

```bash
gcloud auth application-default login

export TF_VAR_organization_id='123456789012'
export TF_VAR_billing_account_id='000000-000000-000000'
export TF_VAR_amp_project_id='e5e2716f-1935-4dd0-b989-d938ab559245'

cd infrastructure/bootstrap
tofu init
tofu plan -out=bootstrap.tfplan
tofu apply bootstrap.tfplan
```

If the apply fails with `invalid_rapt`, your Workspace login expired: run `gcloud auth application-default login` again, then plan and apply again. Partial applies are safe to continue because the state records what was created.

If the apply fails any other way or is unclear, stop: don't rerun it or touch local state until the real cloud state is inspected.

Then move the state into the bucket the apply created, without a second apply:

```bash
tofu output
cp backend.tf.example backend.tf &&
  tofu init -migrate-state -force-copy &&
  tofu state pull >/dev/null &&
  rm -f bootstrap.tfplan terraform.tfstate terraform.tfstate.backup
```

Finally, put the outputs `amp_workload_identity_provider` into `GCP_PROVIDER` in `.agents/setup` and `github_workload_identity_provider` into `.github/workflows/build-*.yml`, and commit them. From then on, orbs of this project get keyless credentials: `analytics-agent` by default, `infra-deploy` through `.agents/gcp-as infra-deploy <command>`.

## After bootstrap (done by the agent)

1. Plan and apply `infrastructure/main` as `infra-deploy`.
2. Check the salt secret has the payload-boundary tag and zero versions, then Timo runs `infrastructure/scripts/create_salt.sh` once.
3. Build the `hello` image, pin its digest, apply paused, then prove one natural run (see `docs/adding-a-job.md`).

## Later bootstrap changes (Timo applies)

Agents open a pull request that changes `infrastructure/bootstrap`; Timo plans and applies it from a checkout of that branch, then the agent checks the effect from an orb and merges. The variables come straight from gcloud (fish shown; run one command per line, since pasted line continuations break):

```fish
gcloud auth application-default login
set -x TF_VAR_organization_id (gcloud projects get-ancestors propel-ynab-rt --format='value(id,type)' | awk '$2 == "organization" { print $1 }')
set -x TF_VAR_billing_account_id (gcloud billing projects describe propel-ynab-rt --format='value(billingAccountName)' | string replace 'billingAccounts/' '')
set -x TF_VAR_amp_project_id e5e2716f-1935-4dd0-b989-d938ab559245
cd infrastructure/bootstrap
test -f backend.tf; or cp backend.tf.example backend.tf
tofu init; and tofu plan -out=change.tfplan
tofu apply change.tfplan; and rm change.tfplan
```

`init` must use the `gcs` backend. Apply only when the plan shows exactly the resources the pull request names; anything else means drift to inspect first. `gcloud projects get-ancestors` takes no `--filter`.
