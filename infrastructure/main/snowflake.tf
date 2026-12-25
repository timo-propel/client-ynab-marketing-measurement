# YNAB's Snowflake (JOB-004): the raw and landing tables, the one-time sync
# bucket and account (docs/decisions.md, decision 10), the loader's credentials
# secret, and the snowflake-loader and id-hashing routes, created paused.

locals {
  snowflake_loads = yamldecode(file("${path.module}/../../pipelines/snowflake/loads.yml")).tables

  # One entry per field list: person-level tables have a restricted source and
  # a hashed landing copy; aggregate tables only a landing table. Both carry
  # the approved columns, the ID columns as STRING, then the derived fields.
  snowflake_field_lists = {
    for file in fileset("${path.module}/../../pipelines/snowflake/field_lists", "*.yml") :
    trimsuffix(file, ".yml") => yamldecode(file("${path.module}/../../pipelines/snowflake/field_lists/${file}")).sources[0]
  }

  snowflake_tables = merge([
    for name, entry in local.snowflake_field_lists : {
      for table in compact([try(entry.source, null), entry.destination]) : table => {
        project_key = startswith(table, "propel-ynab-restricted.") ? "restricted" : "analytics"
        dataset_id  = split(".", table)[1]
        table_id    = split(".", table)[2]
        partition   = try(local.snowflake_loads[name].partition, false) ? local.snowflake_loads[name].date_column : null
        columns = concat(
          [for field in entry.approved_fields : { name = field.name, type = field.type }],
          [for field in coalesce(entry.id_fields, []) : { name = field.name, type = "STRING" }],
          [for field in try(entry.derived_fields, []) : { name = field.name, type = field.type }],
        )
      }
    }
  ]...)

  snowflake_sync_bucket = "propel-ynab-restricted-snowflake-sync"
  snowflake_sync_writer = "snowflake-sync-writer"
}

resource "google_bigquery_table" "snowflake" {
  for_each = local.snowflake_tables

  project             = local.project_ids[each.value.project_key]
  dataset_id          = google_bigquery_dataset.data["${each.value.project_key}:${each.value.dataset_id}"].dataset_id
  table_id            = each.value.table_id
  deletion_protection = true

  dynamic "time_partitioning" {
    for_each = each.value.partition == null ? [] : [each.value.partition]
    content {
      type  = "DAY"
      field = time_partitioning.value
    }
  }

  schema = jsonencode([
    for column in each.value.columns : { name = column.name, type = column.type, mode = "NULLABLE" }
  ])

  lifecycle {
    prevent_destroy = true
  }
}

# The one-time sync's drop zone. Files are restricted data, so they expire
# after 30 days; the loader reads them well before that.
resource "google_storage_bucket" "snowflake_sync" {
  project                     = local.project_ids.restricted
  name                        = local.snowflake_sync_bucket
  location                    = upper(var.region)
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = false

  lifecycle_rule {
    condition {
      age = 30
    }
    action {
      type = "Delete"
    }
  }

  lifecycle {
    prevent_destroy = true
  }
}

# Write-only account for the sync on the YNAB legacy runner. Timo impersonates
# it from the runner for the sync only; set snowflake_sync_open = false after
# the sync to remove the account, so the bucket refuses writes from then on.
resource "google_service_account" "snowflake_sync_writer" {
  count = var.snowflake_sync_open ? 1 : 0

  project      = local.project_ids.runtime
  account_id   = local.snowflake_sync_writer
  display_name = "YNAB Snowflake one-time sync writer"
  description  = "Creates objects in the Snowflake sync bucket only (decision 10). Removed after the sync."
}

resource "google_service_account_iam_member" "snowflake_sync_writer_timo" {
  count = var.snowflake_sync_open ? 1 : 0

  service_account_id = google_service_account.snowflake_sync_writer[0].name
  role               = "roles/iam.serviceAccountTokenCreator"
  member             = "user:timo@partnerwithpropel.com"
}

data "google_iam_policy" "snowflake_sync" {
  # objectCreator: create only, no read, list or delete.
  dynamic "binding" {
    for_each = var.snowflake_sync_open ? [google_service_account.snowflake_sync_writer[0].member] : []
    content {
      role    = "roles/storage.objectCreator"
      members = [binding.value]
    }
  }

  binding {
    role    = "roles/storage.objectViewer"
    members = [local.snowflake_loader]
  }
}

resource "google_storage_bucket_iam_policy" "snowflake_sync" {
  bucket      = google_storage_bucket.snowflake_sync.name
  policy_data = data.google_iam_policy.snowflake_sync.policy_data
}

# Container only: Timo adds the credentials JSON as a version (the deploy
# identity can't), and the loader references it by fixed version.
resource "google_secret_manager_secret" "snowflake_loader_credentials" {
  project             = local.project_ids.runtime
  secret_id           = "snowflake-loader-credentials"
  deletion_protection = true
  deletion_policy     = "PREVENT"

  replication {
    user_managed {
      replicas {
        location = var.region
      }
    }
  }

  lifecycle {
    prevent_destroy = true
  }

  depends_on = [google_project_service.required]
}

data "google_iam_policy" "snowflake_loader_credentials" {
  binding {
    role    = "roles/secretmanager.secretAccessor"
    members = [local.snowflake_loader]
  }
}

resource "google_secret_manager_secret_iam_policy" "snowflake_loader_credentials" {
  project     = google_secret_manager_secret.snowflake_loader_credentials.project
  secret_id   = google_secret_manager_secret.snowflake_loader_credentials.secret_id
  policy_data = data.google_iam_policy.snowflake_loader_credentials.policy_data
}

module "snowflake_loader_scheduled_job" {
  count  = var.snowflake_loader_image_digest != null ? 1 : 0
  source = "../modules/scheduled_job"

  project_id              = local.project_ids.runtime
  region                  = var.region
  image_repository        = local.jobs_repository_id
  deploy_service_account  = local.deploy_service_account
  job_name                = "snowflake-loader"
  image                   = var.snowflake_loader_image_digest
  schedule                = var.snowflake_loader_schedule
  runtime_service_account = google_service_account.jobs["snowflake-loader"].email
  scheduler_paused        = !var.snowflake_loader_schedule_enabled
  job_timeout_seconds     = 21600
  job_memory              = "4Gi"
  environment = merge(
    var.snowflake_credentials_version == null ? {} : { SNOWFLAKE_CREDENTIALS_FILE = "/var/run/secrets/snowflake/credentials.json" },
    var.snowflake_sync_prefix == null ? {} : { SNOWFLAKE_SYNC_PREFIX = var.snowflake_sync_prefix },
    var.snowflake_loader_backfill,
  )
  secret_files = var.snowflake_credentials_version == null ? {} : {
    snowflake-credentials = {
      secret     = google_secret_manager_secret.snowflake_loader_credentials.secret_id
      version    = var.snowflake_credentials_version
      mount_path = "/var/run/secrets/snowflake"
      file_name  = "credentials.json"
    }
  }

  depends_on = [
    google_artifact_registry_repository.jobs,
    google_firestore_field.pipeline_runs_expire_at,
    google_secret_manager_secret_iam_policy.snowflake_loader_credentials,
  ]
}

module "id_hashing_scheduled_job" {
  count  = var.id_hashing_image_digest != null && var.id_hash_salt_version != null ? 1 : 0
  source = "../modules/scheduled_job"

  project_id              = local.project_ids.runtime
  region                  = var.region
  image_repository        = local.jobs_repository_id
  deploy_service_account  = local.deploy_service_account
  job_name                = "id-hashing"
  image                   = var.id_hashing_image_digest
  schedule                = var.id_hashing_schedule
  runtime_service_account = trimprefix(local.id_hashing, "serviceAccount:")
  scheduler_paused        = !var.id_hashing_schedule_enabled
  job_timeout_seconds     = 21600
  job_memory              = "4Gi"
  # A backfill rehashes the same tables and window the loader just loaded.
  environment = merge({ ID_HASH_SALT_FILE = "/var/run/secrets/id-hashing/salt" }, var.snowflake_loader_backfill)
  # The salt's IAM policy (main.tf) and the bootstrap deny let only id-hashing read it.
  secret_files = {
    salt = {
      secret     = google_secret_manager_secret.id_hash_salt.secret_id
      version    = coalesce(var.id_hash_salt_version, "1")
      mount_path = "/var/run/secrets/id-hashing"
      file_name  = "salt"
    }
  }

  depends_on = [
    google_artifact_registry_repository.jobs,
    google_firestore_field.pipeline_runs_expire_at,
    google_secret_manager_secret_iam_policy.id_hash_salt,
  ]
}
