# Ongoing YNAB resources. Every dataset, table, and data bucket must be
# protected against deletion, as required by docs/decisions.md.

locals {
  project_ids = {
    runtime    = "propel-ynab-rt"
    restricted = "propel-ynab-restricted"
    analytics  = "propel-ynab-analytics"
  }

  deploy_service_account = "infra-deploy@propel-ynab-rt.iam.gserviceaccount.com"

  # IAM and Cloud Storage are enabled by bootstrap; this root owns the rest.
  required_services = {
    runtime = toset([
      "artifactregistry.googleapis.com",
      "bigquery.googleapis.com",
      "cloudscheduler.googleapis.com",
      "firestore.googleapis.com",
      "logging.googleapis.com",
      "run.googleapis.com",
      "secretmanager.googleapis.com",
      "workflows.googleapis.com",
    ])
    restricted = toset(["bigquery.googleapis.com", "bigquerystorage.googleapis.com"])
    analytics  = toset(["bigquery.googleapis.com"])
  }

  project_services = {
    for item in flatten([
      for project_key, services in local.required_services : [
        for service in services : {
          key         = "${project_key}:${service}"
          project_key = project_key
          service     = service
        }
      ]
    ]) : item.key => item
  }

  # Source datasets (restricted raw_*, analytics landing_*) are added with each
  # loader. dbt writes staging, core and reporting; serving holds MCP exports.
  datasets = {
    restricted = toset(["raw_snowflake"])
    analytics  = toset(["landing_snowflake", "staging", "core", "reporting", "serving"])
  }

  dataset_resources = {
    for item in flatten([
      for project_key, datasets in local.datasets : [
        for dataset_id in datasets : {
          key         = "${project_key}:${dataset_id}"
          project_key = project_key
          dataset_id  = dataset_id
        }
      ]
    ]) : item.key => item
  }

  service_accounts = {
    dbt = {
      account_id   = "dbt-job"
      display_name = "YNAB dbt job"
      description  = "Builds analytics models from approved analytics datasets."
    }
    data-checks = {
      account_id   = "data-checks"
      display_name = "YNAB data checks"
      description  = "Reads analytics table metadata and the newest spend day for the data checks."
    }
    snowflake-loader = {
      account_id   = "snowflake-loader"
      display_name = "YNAB Snowflake loader"
      description  = "Loads YNAB's Snowflake tables into raw_snowflake and landing_snowflake."
    }
  }

  # analytics-agent and id-hashing are created by bootstrap.
  analytics_agent = "serviceAccount:analytics-agent@${local.project_ids.runtime}.iam.gserviceaccount.com"
  id_hashing      = "serviceAccount:id-hashing@${local.project_ids.runtime}.iam.gserviceaccount.com"

  snowflake_loader = google_service_account.jobs["snowflake-loader"].member

  # The Snowflake loader writes raw_snowflake and the aggregate landing tables;
  # id-hashing reads raw_snowflake and writes the hashed landing tables.
  dataset_access = {
    for key, item in local.dataset_resources : key => {
      dataOwner = [item.project_key == "restricted" ? google_service_account.restricted_dataset_owner.member : "user:timo@partnerwithpropel.com"]
      dataEditor = concat(
        item.project_key == "analytics" && contains(["staging", "core", "reporting", "serving"], item.dataset_id) ? [
          google_service_account.jobs["dbt"].member,
        ] : [],
        key == "restricted:raw_snowflake" ? [local.snowflake_loader] : [],
        key == "analytics:landing_snowflake" ? [local.snowflake_loader, local.id_hashing] : [],
      )
      dataViewer = concat(
        item.project_key == "analytics" ? [local.analytics_agent, google_service_account.jobs["data-checks"].member] : [],
        key == "restricted:raw_snowflake" ? [local.id_hashing] : [],
        item.project_key == "analytics" && startswith(item.dataset_id, "landing_") ? [google_service_account.jobs["dbt"].member] : [],
      )
      # Table size and modified time only, no rows (Timo, 30 Dec 2026, JOB-010).
      metadataViewer = key == "restricted:raw_snowflake" ? [google_service_account.jobs["data-checks"].member] : []
    }
  }

  data_access_audit_configs = {
    for pair in setproduct(
      ["restricted", "analytics"],
      ["bigquery.googleapis.com", "storage.googleapis.com"]
      ) : "${pair[0]}:${pair[1]}" => {
      project_key = pair[0]
      service     = pair[1]
    }
  }
}

resource "google_project_service" "required" {
  for_each = local.project_services

  project            = local.project_ids[each.value.project_key]
  service            = each.value.service
  disable_on_destroy = false
}

resource "google_service_account" "jobs" {
  for_each = local.service_accounts

  project      = local.project_ids.runtime
  account_id   = each.value.account_id
  display_name = each.value.display_name
  description  = each.value.description
}

# BigQuery needs a direct owner on every dataset policy. Nobody has standing
# access to restricted data (decision 9), so restricted datasets are owned by
# this account, which has no keys and that no person or job can act as.
resource "google_service_account" "restricted_dataset_owner" {
  project      = local.project_ids.runtime
  account_id   = "restricted-dataset-owner"
  display_name = "YNAB restricted dataset owner"
  description  = "Provides the direct owner BigQuery requires on restricted dataset policies."
}

resource "google_project_iam_member" "bigquery_job_users" {
  for_each = {
    id-hashing       = { project = "restricted", member = local.id_hashing }
    snowflake-loader = { project = "restricted", member = google_service_account.jobs["snowflake-loader"].member }
    dbt              = { project = "analytics", member = google_service_account.jobs["dbt"].member }
    data-checks      = { project = "analytics", member = google_service_account.jobs["data-checks"].member }
    analytics-agent  = { project = "analytics", member = local.analytics_agent }
  }

  project = local.project_ids[each.value.project]
  role    = "roles/bigquery.jobUser"
  member  = each.value.member
}

# id-hashing streams raw_snowflake through the BigQuery Storage Read API.
resource "google_project_iam_member" "id_hashing_read_sessions" {
  project = local.project_ids.restricted
  role    = "roles/bigquery.readSessionUser"
  member  = local.id_hashing
}

resource "google_project_iam_member" "analytics_admin" {
  project = local.project_ids.analytics
  role    = "roles/bigquery.admin"
  member  = "user:timo@partnerwithpropel.com"
}

resource "google_bigquery_dataset" "data" {
  for_each = local.dataset_resources

  project                    = local.project_ids[each.value.project_key]
  dataset_id                 = each.value.dataset_id
  location                   = var.region
  delete_contents_on_destroy = false
  deletion_policy            = "PREVENT"

  lifecycle {
    prevent_destroy = true
  }

  depends_on = [google_project_service.required]
}

data "google_iam_policy" "dataset_access" {
  for_each = local.dataset_resources

  dynamic "binding" {
    for_each = { for role, members in local.dataset_access[each.key] : role => members if length(members) > 0 }

    content {
      role    = "roles/bigquery.${binding.key}"
      members = sort(binding.value)
    }
  }
}

resource "google_bigquery_dataset_iam_policy" "access" {
  for_each = local.dataset_resources

  project     = local.project_ids[each.value.project_key]
  dataset_id  = google_bigquery_dataset.data[each.key].dataset_id
  policy_data = data.google_iam_policy.dataset_access[each.key].policy_data
}

resource "google_project_iam_audit_config" "data_access" {
  for_each = local.data_access_audit_configs

  project = local.project_ids[each.value.project_key]
  service = each.value.service

  audit_log_config {
    log_type = "DATA_READ"
  }

  audit_log_config {
    log_type = "DATA_WRITE"
  }

  depends_on = [google_project_service.required]
}

data "google_tags_tag_key" "secret_payload_boundary" {
  parent     = "projects/${local.project_ids.runtime}"
  short_name = "secret-payload-boundary"
}

data "google_tags_tag_value" "id_hash_salt" {
  parent     = data.google_tags_tag_key.secret_payload_boundary.id
  short_name = "id-hash-salt"
}

# Container only. The salt value is added once by scripts/create_salt.sh, never
# by Terraform, and referenced by fixed version.
resource "google_secret_manager_secret" "id_hash_salt" {
  project             = local.project_ids.runtime
  secret_id           = "id-hash-salt"
  deletion_protection = true
  deletion_policy     = "PREVENT"
  tags                = { (data.google_tags_tag_key.secret_payload_boundary.id) = data.google_tags_tag_value.id_hash_salt.id }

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

data "google_iam_policy" "id_hash_salt" {
  binding {
    role    = "roles/secretmanager.secretAccessor"
    members = [local.id_hashing]
  }

  binding {
    role    = "roles/secretmanager.secretVersionAdder"
    members = ["serviceAccount:${local.deploy_service_account}"]
  }
}

resource "google_secret_manager_secret_iam_policy" "id_hash_salt" {
  project     = google_secret_manager_secret.id_hash_salt.project
  secret_id   = google_secret_manager_secret.id_hash_salt.secret_id
  policy_data = data.google_iam_policy.id_hash_salt.policy_data
}
