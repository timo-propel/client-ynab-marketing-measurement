locals {
  projects = {
    runtime = {
      project_id = "propel-ynab-rt"
      name       = "YNAB runtime"
    }
    restricted = {
      project_id = "propel-ynab-restricted"
      name       = "YNAB restricted"
    }
    analytics = {
      project_id = "propel-ynab-analytics"
      name       = "YNAB analytics"
    }
  }

  deploy_roles = {
    runtime = toset([
      "roles/iam.serviceAccountAdmin",
      "roles/resourcemanager.projectIamAdmin",
      "roles/serviceusage.serviceUsageAdmin",
    ])
    restricted = toset([
      "roles/iam.serviceAccountAdmin",
      "roles/resourcemanager.projectIamAdmin",
      "roles/serviceusage.serviceUsageAdmin",
    ])
    analytics = toset([
      "roles/iam.serviceAccountAdmin",
      "roles/resourcemanager.projectIamAdmin",
      "roles/serviceusage.serviceUsageAdmin",
    ])
  }

  bigquery_infrastructure_permissions = [
    "bigquery.datasets.create",
    "bigquery.datasets.get",
    "bigquery.datasets.getIamPolicy",
    "bigquery.datasets.setIamPolicy",
    "bigquery.datasets.update",
    "bigquery.tables.create",
    "bigquery.tables.get",
    "bigquery.tables.getIamPolicy",
    "bigquery.tables.list",
    "bigquery.tables.setIamPolicy",
    "bigquery.tables.update",
  ]

  data_infrastructure_permissions = {
    analytics = local.bigquery_infrastructure_permissions
    restricted = concat(local.bigquery_infrastructure_permissions, [
      "storage.buckets.create",
      "storage.buckets.get",
      "storage.buckets.getIamPolicy",
      "storage.buckets.list",
      "storage.buckets.setIamPolicy",
      "storage.buckets.update",
    ])
  }

  credential_minting_tag = {
    key_short_name   = "credential-minting"
    value_short_name = "deploy-exempt"
  }

  amp_orb_credential_tag_value = "amp-orb-exempt"

  id_hash_salt_tag = {
    key_short_name   = "secret-payload-boundary"
    value_short_name = "id-hash-salt"
  }

  scheduled_runtime_infrastructure_permissions = [
    "artifactregistry.locations.get",
    "artifactregistry.locations.list",
    "artifactregistry.repositories.create",
    "artifactregistry.repositories.get",
    "artifactregistry.repositories.getIamPolicy",
    "artifactregistry.repositories.setIamPolicy",
    "artifactregistry.repositories.update",
    "cloudscheduler.jobs.create",
    "cloudscheduler.jobs.enable",
    "cloudscheduler.jobs.fullView",
    "cloudscheduler.jobs.get",
    "cloudscheduler.jobs.pause",
    "cloudscheduler.jobs.update",
    "cloudscheduler.locations.get",
    "cloudscheduler.locations.list",
    "resourcemanager.projects.get",
    "run.jobs.create",
    "run.jobs.get",
    "run.jobs.getIamPolicy",
    "run.jobs.setIamPolicy",
    "run.jobs.update",
    "run.locations.list",
    "run.operations.get",
    "workflows.locations.get",
    "workflows.locations.list",
    "workflows.operations.get",
    "workflows.workflows.create",
    "workflows.workflows.get",
    "workflows.workflows.update",
  ]

  firestore_infrastructure_permissions = [
    "datastore.databases.create",
    "datastore.databases.get",
    "datastore.databases.getMetadata",
    "datastore.databases.list",
    "datastore.databases.update",
    "datastore.locations.get",
    "datastore.locations.list",
    "datastore.operations.get",
    "datastore.operations.list",
    "datastore.schemas.create",
    "datastore.schemas.get",
    "datastore.schemas.list",
    "datastore.schemas.update",
  ]

  secret_infrastructure_permissions = [
    "resourcemanager.projects.get",
    "resourcemanager.tagKeys.get",
    "resourcemanager.tagKeys.list",
    "resourcemanager.tagValues.get",
    "resourcemanager.tagValues.list",
    "secretmanager.locations.get",
    "secretmanager.locations.list",
    "secretmanager.secrets.create",
    "secretmanager.secrets.createTagBinding",
    "secretmanager.secrets.get",
    "secretmanager.secrets.getIamPolicy",
    "secretmanager.secrets.list",
    "secretmanager.secrets.listEffectiveTags",
    "secretmanager.secrets.listTagBindings",
    "secretmanager.secrets.setIamPolicy",
    "secretmanager.secrets.update",
    "secretmanager.versions.get",
    "secretmanager.versions.list",
  ]

  deploy_service_account_full_name = "//iam.googleapis.com/projects/${google_project.ynab["runtime"].number}/serviceAccounts/${google_service_account.deploy.unique_id}"

  # Every identity in the pool; the provider condition admits only the
  # configured Amp project and user.
  amp_orb_principal_set = "principalSet://iam.googleapis.com/projects/${google_project.ynab["runtime"].number}/locations/global/workloadIdentityPools/${google_iam_workload_identity_pool.amp_orbs.workload_identity_pool_id}/*"

  bootstrap_apis = toset([
    "billingbudgets.googleapis.com",
    "cloudbilling.googleapis.com",
    "cloudresourcemanager.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "monitoring.googleapis.com",
    "orgpolicy.googleapis.com",
    "serviceusage.googleapis.com",
    "storage.googleapis.com",
    "sts.googleapis.com",
  ])
}

resource "google_folder" "ynab" {
  display_name        = "YNAB"
  parent              = "organizations/${var.organization_id}"
  deletion_protection = true

  lifecycle {
    prevent_destroy = true
  }
}

resource "google_project" "ynab" {
  for_each = local.projects

  project_id          = each.value.project_id
  name                = each.value.name
  folder_id           = google_folder.ynab.folder_id
  billing_account     = var.billing_account_id
  auto_create_network = false
  deletion_policy     = "PREVENT"

  lifecycle {
    prevent_destroy = true
  }
}

resource "google_project_service" "bootstrap" {
  for_each = {
    for pair in setproduct(keys(local.projects), local.bootstrap_apis) :
    "${pair[0]}:${pair[1]}" => {
      project = local.projects[pair[0]].project_id
      service = pair[1]
    }
  }

  project            = google_project.ynab[split(":", each.key)[0]].project_id
  service            = each.value.service
  disable_on_destroy = false
}

resource "google_storage_bucket" "terraform_state" {
  name                        = "${local.projects.runtime.project_id}-terraform-state"
  project                     = google_project.ynab["runtime"].project_id
  location                    = "EUROPE-WEST3"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = false

  versioning {
    enabled = true
  }

  soft_delete_policy {
    retention_duration_seconds = 604800
  }

  lifecycle {
    prevent_destroy = true
  }

  depends_on = [google_project_service.bootstrap]
}

resource "google_service_account" "deploy" {
  project      = google_project.ynab["runtime"].project_id
  account_id   = "infra-deploy"
  display_name = "YNAB infrastructure deploy"
  description  = "Keyless Terraform deploy identity, reached from Amp orbs."

  depends_on = [google_project_service.bootstrap]
}

resource "google_tags_tag_key" "credential_minting" {
  parent          = "projects/${google_project.ynab["runtime"].project_id}"
  short_name      = local.credential_minting_tag.key_short_name
  description     = "Marks the deploy service account as a credential-minting target for Amp orbs."
  deletion_policy = "PREVENT"
}

resource "google_tags_tag_value" "deploy_credential_exemption" {
  parent          = google_tags_tag_key.credential_minting.id
  short_name      = local.credential_minting_tag.value_short_name
  description     = "Exempts only the deploy service account from the Amp orb credential deny."
  deletion_policy = "PREVENT"
}

resource "google_tags_tag_key" "secret_payload_boundary" {
  parent          = "projects/${google_project.ynab["runtime"].project_id}"
  short_name      = local.id_hash_salt_tag.key_short_name
  description     = "Scopes payload-access deny policies to explicitly tagged runtime secrets."
  deletion_policy = "PREVENT"
}

resource "google_tags_tag_value" "id_hash_salt" {
  parent          = google_tags_tag_key.secret_payload_boundary.id
  short_name      = local.id_hash_salt_tag.value_short_name
  description     = "Marks the ID hashing salt whose payload is readable only by the hashing job."
  deletion_policy = "PREVENT"
}

resource "google_service_account_iam_member" "timo_deploy_service_account_admin" {
  service_account_id = google_service_account.deploy.name
  role               = "roles/iam.serviceAccountAdmin"
  member             = "user:timo@partnerwithpropel.com"
}

resource "google_service_account_iam_member" "timo_deploy_tag_user" {
  service_account_id = google_service_account.deploy.name
  role               = "roles/resourcemanager.tagUser"
  member             = "user:timo@partnerwithpropel.com"
}

resource "google_tags_tag_value_iam_member" "timo_deploy_credential_exemption_tag_user" {
  tag_value = google_tags_tag_value.deploy_credential_exemption.id
  role      = "roles/resourcemanager.tagUser"
  member    = "user:timo@partnerwithpropel.com"
}

resource "google_tags_tag_binding" "deploy_credential_exemption" {
  parent          = local.deploy_service_account_full_name
  tag_value       = google_tags_tag_value.deploy_credential_exemption.id
  deletion_policy = "PREVENT"

  depends_on = [
    google_service_account_iam_member.timo_deploy_service_account_admin,
    google_service_account_iam_member.timo_deploy_tag_user,
    google_tags_tag_value_iam_member.timo_deploy_credential_exemption_tag_user,
  ]
}

resource "google_storage_bucket_iam_member" "deploy_state" {
  bucket = google_storage_bucket.terraform_state.name
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${google_service_account.deploy.email}"
}

resource "google_iam_workload_identity_pool" "github_actions" {
  project                   = google_project.ynab["runtime"].project_id
  workload_identity_pool_id = "github-actions"
  display_name              = "YNAB GitHub Actions"
  description               = "Keyless identity pool restricted to the client-ynab-marketing-measurement repository main branch."
}

resource "google_iam_workload_identity_pool_provider" "github_actions" {
  project                            = google_project.ynab["runtime"].project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.github_actions.workload_identity_pool_id
  workload_identity_pool_provider_id = "github"
  display_name                       = "YNAB GitHub"

  attribute_mapping = {
    "google.subject"       = "assertion.sub"
    "attribute.repository" = "assertion.repository"
    "attribute.ref"        = "assertion.ref"
  }
  attribute_condition = "assertion.repository == '${var.github_repository}' && assertion.ref == 'refs/heads/main'"

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

resource "google_service_account" "github_image_builder" {
  project      = google_project.ynab["runtime"].project_id
  account_id   = "github-image-builder"
  display_name = "YNAB GitHub image builder"
  description  = "Keyless GitHub Actions identity that can push only to the client-ynab-marketing-measurement jobs repository."
}

resource "google_service_account_iam_member" "github_image_builder_wif" {
  service_account_id = google_service_account.github_image_builder.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/projects/${google_project.ynab["runtime"].number}/locations/global/workloadIdentityPools/${google_iam_workload_identity_pool.github_actions.workload_identity_pool_id}/attribute.repository/${var.github_repository}"

  depends_on = [google_iam_workload_identity_pool_provider.github_actions]
}

resource "google_iam_workload_identity_pool" "amp_orbs" {
  project                   = google_project.ynab["runtime"].project_id
  workload_identity_pool_id = "amp-orbs"
  display_name              = "YNAB Amp orbs"
  description               = "Keyless identity pool restricted to one Amp project and user."
}

resource "google_iam_workload_identity_pool_provider" "amp" {
  project                            = google_project.ynab["runtime"].project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.amp_orbs.workload_identity_pool_id
  workload_identity_pool_provider_id = "ampcode"
  display_name                       = "YNAB Amp"

  # Amp's composite sub can exceed Google's 127-byte subject limit; thread_id
  # is unique per orb and absent from project-setup tokens, which are refused.
  attribute_mapping = {
    "google.subject"         = "assertion.thread_id"
    "attribute.project_id"   = "assertion.project_id"
    "attribute.user_id"      = "assertion.user_id"
    "attribute.workspace_id" = "assertion.workspace_id"
  }
  attribute_condition = "assertion.project_id == '${var.amp_project_id}' && assertion.user_id == '${var.amp_user_id}' && assertion.token_use == 'exchanged'"

  oidc {
    issuer_uri        = "https://ampcode.com/api/workload-identity"
    allowed_audiences = ["https://iam.googleapis.com/projects/${google_project.ynab["runtime"].number}/locations/global/workloadIdentityPools/amp-orbs/providers/ampcode"]
  }
}

# Read-only identity for agents and the serving MCP; created here so the Amp
# orb exemption tag can be bound before main exists.
resource "google_service_account" "analytics_agent" {
  project      = google_project.ynab["runtime"].project_id
  account_id   = "analytics-agent"
  display_name = "YNAB analytics agent"
  description  = "Queries analytics datasets without access to restricted data."

  depends_on = [google_project_service.bootstrap]
}

# The ID hashing job's identity is the only exception in the salt payload deny
# below, and deny policies accept only principals that already exist.
resource "google_service_account" "id_hashing" {
  project      = google_project.ynab["runtime"].project_id
  account_id   = "id-hashing"
  display_name = "YNAB ID hashing job"
  description  = "Hashes restricted identifiers and writes approved analytics landing data."

  depends_on = [google_project_service.bootstrap]
}

resource "google_tags_tag_value" "amp_orb_credential_exemption" {
  parent          = google_tags_tag_key.credential_minting.id
  short_name      = local.amp_orb_credential_tag_value
  description     = "Exempts only the read-only analytics agent from the Amp orb credential deny."
  deletion_policy = "PREVENT"
}

resource "google_service_account_iam_member" "timo_analytics_agent_tag_user" {
  service_account_id = google_service_account.analytics_agent.name
  role               = "roles/resourcemanager.tagUser"
  member             = "user:timo@partnerwithpropel.com"
}

resource "google_tags_tag_value_iam_member" "timo_amp_orb_credential_exemption_tag_user" {
  tag_value = google_tags_tag_value.amp_orb_credential_exemption.id
  role      = "roles/resourcemanager.tagUser"
  member    = "user:timo@partnerwithpropel.com"
}

resource "google_tags_tag_binding" "analytics_agent_amp_orb_credential_exemption" {
  parent          = "//iam.googleapis.com/projects/${google_project.ynab["runtime"].number}/serviceAccounts/${google_service_account.analytics_agent.unique_id}"
  tag_value       = google_tags_tag_value.amp_orb_credential_exemption.id
  deletion_policy = "PREVENT"

  depends_on = [
    google_service_account_iam_member.timo_analytics_agent_tag_user,
    google_tags_tag_value_iam_member.timo_amp_orb_credential_exemption_tag_user,
  ]
}

# The folder deny limits the pool to the two tagged accounts before either
# grant exists, so a later stray grant cannot widen Amp orb access.
resource "google_service_account_iam_member" "amp_orbs_wif" {
  for_each = {
    analytics-agent = google_service_account.analytics_agent.name
    infra-deploy    = google_service_account.deploy.name
  }

  service_account_id = each.value
  role               = "roles/iam.workloadIdentityUser"
  member             = local.amp_orb_principal_set

  depends_on = [
    google_iam_workload_identity_pool_provider.amp,
    google_iam_deny_policy.secret_values,
    google_tags_tag_binding.analytics_agent_amp_orb_credential_exemption,
  ]
}

resource "google_project_iam_member" "github_image_builder_quota" {
  project = google_project.ynab["runtime"].project_id
  role    = "roles/serviceusage.serviceUsageConsumer"
  member  = google_service_account.github_image_builder.member
}

resource "google_project_iam_member" "deploy" {
  for_each = {
    for item in flatten([
      for project_key, roles in local.deploy_roles : [
        for role in roles : {
          key         = "${project_key}:${role}"
          project_key = project_key
          role        = role
        }
      ]
    ]) : item.key => item
  }

  project = google_project.ynab[each.value.project_key].project_id
  role    = each.value.role
  member  = "serviceAccount:${google_service_account.deploy.email}"
}

resource "google_project_iam_custom_role" "data_infrastructure" {
  for_each = toset(["restricted", "analytics"])

  project     = google_project.ynab[each.key].project_id
  role_id     = "dataInfrastructureManager"
  title       = "YNAB data infrastructure manager"
  description = "Manages BigQuery and Cloud Storage structure and IAM without table or object data permissions."
  permissions = local.data_infrastructure_permissions[each.key]
}

resource "google_project_iam_member" "deploy_data_infrastructure" {
  for_each = google_project_iam_custom_role.data_infrastructure

  project = google_project.ynab[each.key].project_id
  role    = each.value.name
  member  = "serviceAccount:${google_service_account.deploy.email}"
}

resource "google_project_iam_custom_role" "scheduled_runtime_infrastructure" {
  project     = google_project.ynab["runtime"].project_id
  role_id     = "scheduledRuntimeInfrastructure"
  title       = "YNAB scheduled runtime infrastructure manager"
  description = "Maintains protected scheduled runtime definitions and IAM without running jobs or executions, transferring artifacts, or reading payloads."
  permissions = local.scheduled_runtime_infrastructure_permissions
}

resource "google_project_iam_member" "deploy_scheduled_runtime_infrastructure" {
  project = google_project.ynab["runtime"].project_id
  role    = google_project_iam_custom_role.scheduled_runtime_infrastructure.name
  member  = "serviceAccount:${google_service_account.deploy.email}"
}

resource "google_project_iam_custom_role" "scheduled_job_observer" {
  project     = google_project.ynab["runtime"].project_id
  role_id     = "scheduledJobObserver"
  title       = "YNAB scheduled job observer"
  description = "Lets Workflows wait for the one Cloud Run execution they start."
  permissions = [
    "run.executions.get",
    "run.operations.get",
  ]
}

resource "google_project_iam_custom_role" "scheduled_job_run_state" {
  project     = google_project.ynab["runtime"].project_id
  role_id     = "scheduledJobRunState"
  title       = "YNAB scheduled job run state writer"
  description = "Lets Workflows create and update bounded Firestore run records without reading them."
  permissions = [
    "datastore.entities.create",
    "datastore.entities.update",
  ]
}

resource "google_project_iam_custom_role" "scheduled_workflow_executor" {
  project     = google_project.ynab["runtime"].project_id
  role_id     = "scheduledWorkflowExecutor"
  title       = "YNAB scheduled Workflow executor"
  description = "Lets Scheduler create Workflow executions without reading, cancelling, or managing them."
  permissions = ["workflows.executions.create"]
}

# Manual operation for Amp backfills. The deploy identity may start and watch
# Workflow executions (Workflows has no per-workflow IAM, so this covers every
# runtime route), and read runtime logs, which carry only counts and fixed codes.
resource "google_project_iam_custom_role" "manual_workflow_runner" {
  project     = google_project.ynab["runtime"].project_id
  role_id     = "manualWorkflowRunner"
  title       = "YNAB manual Workflow runner"
  description = "Starts and reads Workflow executions without cancelling them or changing Workflow definitions."
  permissions = [
    "workflows.executions.create",
    "workflows.executions.get",
    "workflows.executions.list",
  ]
}

resource "google_project_iam_member" "deploy_manual_workflow_runner" {
  project = google_project.ynab["runtime"].project_id
  role    = google_project_iam_custom_role.manual_workflow_runner.name
  member  = "serviceAccount:${google_service_account.deploy.email}"
}

# Proof of scheduled runs: the deploy identity may read the run records the
# Workflows write (metadata only, no data or error text) and the Cloud Run
# executions they name, so an Amp orb can match a natural run end to end.
resource "google_project_iam_custom_role" "run_record_reader" {
  project     = google_project.ynab["runtime"].project_id
  role_id     = "runRecordReader"
  title       = "YNAB run record reader"
  description = "Reads Firestore run records and Cloud Run executions without writing either."
  permissions = [
    "datastore.entities.get",
    "datastore.entities.list",
    "run.executions.get",
    "run.executions.list",
  ]
}

resource "google_project_iam_member" "deploy_run_record_reader" {
  project = google_project.ynab["runtime"].project_id
  role    = google_project_iam_custom_role.run_record_reader.name
  member  = "serviceAccount:${google_service_account.deploy.email}"
}

resource "google_project_iam_member" "deploy_runtime_log_viewer" {
  project = google_project.ynab["runtime"].project_id
  role    = "roles/logging.viewer"
  member  = "serviceAccount:${google_service_account.deploy.email}"
}

resource "google_project_iam_custom_role" "firestore_infrastructure" {
  project     = google_project.ynab["runtime"].project_id
  role_id     = "firestoreInfrastructureManager"
  title       = "YNAB Firestore infrastructure manager"
  description = "Creates and updates Firestore databases, fields, TTL configuration, and related operations without document access."
  permissions = local.firestore_infrastructure_permissions
}

resource "google_project_iam_member" "deploy_firestore_infrastructure" {
  project = google_project.ynab["runtime"].project_id
  role    = google_project_iam_custom_role.firestore_infrastructure.name
  member  = "serviceAccount:${google_service_account.deploy.email}"
}

resource "google_project_iam_custom_role" "secret_infrastructure" {
  project     = google_project.ynab["runtime"].project_id
  role_id     = "secretInfrastructureManager"
  title       = "YNAB secret infrastructure manager"
  description = "Manages secret containers, IAM, tags, and version metadata without payload access or version lifecycle control."
  permissions = local.secret_infrastructure_permissions
}

resource "google_project_iam_member" "deploy_secret_infrastructure" {
  project = google_project.ynab["runtime"].project_id
  role    = google_project_iam_custom_role.secret_infrastructure.name
  member  = "serviceAccount:${google_service_account.deploy.email}"
}

resource "google_tags_tag_value_iam_member" "deploy_id_hash_salt_tag_user" {
  tag_value = google_tags_tag_value.id_hash_salt.id
  role      = "roles/resourcemanager.tagUser"
  member    = "serviceAccount:${google_service_account.deploy.email}"
}

resource "google_project_iam_member" "timo_restricted_data_infrastructure" {
  project = google_project.ynab["restricted"].project_id
  role    = google_project_iam_custom_role.data_infrastructure["restricted"].name
  member  = "user:timo@partnerwithpropel.com"
}

resource "google_project_iam_member" "timo_refresh_viewer" {
  for_each = merge(
    {
      for pair in setproduct(
        ["restricted", "analytics"],
        ["roles/iam.roleViewer", "roles/serviceusage.serviceUsageViewer"],
        ) : "${pair[0]}:${pair[1]}" => {
        project_key = pair[0]
        role        = pair[1]
      }
    },
    {
      "restricted:roles/monitoring.notificationChannelViewer" = {
        project_key = "restricted"
        role        = "roles/monitoring.notificationChannelViewer"
      }
      "analytics:roles/monitoring.notificationChannelViewer" = {
        project_key = "analytics"
        role        = "roles/monitoring.notificationChannelViewer"
      }
      "analytics:roles/serviceusage.serviceUsageConsumer" = {
        project_key = "analytics"
        role        = "roles/serviceusage.serviceUsageConsumer"
      }
    },
  )

  project = google_project.ynab[each.value.project_key].project_id
  role    = each.value.role
  member  = "user:timo@partnerwithpropel.com"
}

resource "google_iam_deny_policy" "restricted_data" {
  parent          = urlencode("cloudresourcemanager.googleapis.com/projects/${google_project.ynab["restricted"].project_id}")
  name            = "deploy-cannot-read-restricted-data"
  display_name    = "Deploy identity cannot read restricted data"
  deletion_policy = "PREVENT"

  rules {
    description = "Deny restricted BigQuery jobs and table/model data operations to the deploy identity."
    deny_rule {
      denied_principals = [
        "principal://iam.googleapis.com/projects/-/serviceAccounts/${google_service_account.deploy.email}",
      ]
      denied_permissions = [
        "bigquery.googleapis.com/jobs.create",
        "bigquery.googleapis.com/jobs.createGlobalQuery",
        "bigquery.googleapis.com/models.create",
        "bigquery.googleapis.com/models.delete",
        "bigquery.googleapis.com/models.export",
        "bigquery.googleapis.com/models.getData",
        "bigquery.googleapis.com/models.updateData",
        "bigquery.googleapis.com/objectRefs.read",
        "bigquery.googleapis.com/objectRefs.write",
        "bigquery.googleapis.com/rowAccessPolicies.getFilteredData",
        "bigquery.googleapis.com/tables.createSnapshot",
        "bigquery.googleapis.com/tables.delete",
        "bigquery.googleapis.com/tables.deleteSnapshot",
        "bigquery.googleapis.com/tables.export",
        "bigquery.googleapis.com/tables.getData",
        "bigquery.googleapis.com/tables.restoreSnapshot",
        "bigquery.googleapis.com/tables.updateData",
      ]
    }
  }

  rules {
    description = "Deny all restricted object data operations to the deploy identity."
    deny_rule {
      denied_principals = [
        "principal://iam.googleapis.com/projects/-/serviceAccounts/${google_service_account.deploy.email}",
      ]
      denied_permissions = [
        "storage.googleapis.com/multipartUploads.abort",
        "storage.googleapis.com/multipartUploads.create",
        "storage.googleapis.com/multipartUploads.list",
        "storage.googleapis.com/multipartUploads.listParts",
        "storage.googleapis.com/objects.create",
        "storage.googleapis.com/objects.createContext",
        "storage.googleapis.com/objects.delete",
        "storage.googleapis.com/objects.deleteContext",
        "storage.googleapis.com/objects.get",
        "storage.googleapis.com/objects.getIamPolicy",
        "storage.googleapis.com/objects.list",
        "storage.googleapis.com/objects.move",
        "storage.googleapis.com/objects.overrideUnlockedRetention",
        "storage.googleapis.com/objects.restore",
        "storage.googleapis.com/objects.setIamPolicy",
        "storage.googleapis.com/objects.setRetention",
        "storage.googleapis.com/objects.update",
        "storage.googleapis.com/objects.updateContext",
      ]
    }
  }
}

resource "google_iam_deny_policy" "secret_values" {
  parent          = urlencode("cloudresourcemanager.googleapis.com/folders/${google_folder.ynab.folder_id}")
  name            = "deploy-cannot-read-secret-values"
  display_name    = "Deploy identity sensitive-access boundary"
  deletion_policy = "PREVENT"

  rules {
    description = "Deny Secret Manager payload access to the deploy identity in every YNAB project."
    deny_rule {
      denied_principals = [
        "principal://iam.googleapis.com/projects/-/serviceAccounts/${google_service_account.deploy.email}",
      ]
      denied_permissions = [
        "secretmanager.googleapis.com/versions.access",
      ]
    }
  }

  rules {
    description = "Deny ID hashing salt payload access to every principal except the ID hashing job."
    deny_rule {
      denied_principals = [
        "principalSet://goog/public:all",
      ]
      exception_principals = [
        "principal://iam.googleapis.com/projects/-/serviceAccounts/${google_service_account.id_hashing.email}",
      ]
      denied_permissions = [
        "secretmanager.googleapis.com/versions.access",
      ]

      denial_condition {
        title       = "Deny access only to the tagged ID hashing salt"
        description = "Other present and future runtime secrets are outside this dedicated payload boundary."
        expression  = "resource.matchTag('${google_tags_tag_key.secret_payload_boundary.namespaced_name}', '${local.id_hash_salt_tag.value_short_name}')"
      }
    }
  }

  rules {
    description = "Deny the deploy identity from minting or signing credentials as any YNAB service account."
    deny_rule {
      denied_principals = [
        "principal://iam.googleapis.com/projects/-/serviceAccounts/${google_service_account.deploy.email}",
      ]
      denied_permissions = [
        "iam.googleapis.com/serviceAccounts.getAccessToken",
        "iam.googleapis.com/serviceAccounts.getOpenIdToken",
        "iam.googleapis.com/serviceAccounts.implicitDelegation",
        "iam.googleapis.com/serviceAccounts.signBlob",
        "iam.googleapis.com/serviceAccounts.signJwt",
      ]
    }
  }

  rules {
    description = "Allow Amp orbs to mint only the deploy and read-only analytics agent credentials."
    deny_rule {
      denied_principals = [local.amp_orb_principal_set]
      denied_permissions = [
        "iam.googleapis.com/serviceAccounts.getAccessToken",
        "iam.googleapis.com/serviceAccounts.getOpenIdToken",
        "iam.googleapis.com/serviceAccounts.implicitDelegation",
        "iam.googleapis.com/serviceAccounts.signBlob",
        "iam.googleapis.com/serviceAccounts.signJwt",
      ]

      denial_condition {
        title       = "Deny Amp orb credentials except for the two tagged accounts"
        description = "Job identities and future service accounts remain denied."
        expression  = "!resource.matchTag('${google_tags_tag_key.credential_minting.namespaced_name}', '${local.credential_minting_tag.value_short_name}') && !resource.matchTag('${google_tags_tag_key.credential_minting.namespaced_name}', '${local.amp_orb_credential_tag_value}')"
      }
    }
  }
}

resource "google_org_policy_policy" "resource_locations" {
  provider = google.orgpolicy

  name   = "${google_folder.ynab.name}/policies/gcp.resourceLocations"
  parent = google_folder.ynab.name

  spec {
    rules {
      values {
        allowed_values = ["in:us-east4-locations"]
      }
    }
  }

  depends_on = [google_project_service.bootstrap]
}

resource "google_org_policy_policy" "allowed_policy_members" {
  provider = google.orgpolicy

  name   = "${google_folder.ynab.name}/policies/iam.managed.allowedPolicyMembers"
  parent = google_folder.ynab.name

  spec {
    rules {
      enforce = "TRUE"
      parameters = jsonencode({
        allowedPrincipalSets = [
          "//cloudresourcemanager.googleapis.com/organizations/${var.organization_id}",
        ]
      })
    }
  }

  depends_on = [google_project_service.bootstrap]
}

resource "google_org_policy_policy" "disable_service_account_keys" {
  provider = google.orgpolicy

  name   = "${google_folder.ynab.name}/policies/iam.managed.disableServiceAccountKeyCreation"
  parent = google_folder.ynab.name

  spec {
    rules {
      enforce = "TRUE"
    }
  }

  depends_on = [google_project_service.bootstrap]
}

resource "google_org_policy_policy" "disable_service_account_key_upload" {
  provider = google.orgpolicy

  name   = "${google_folder.ynab.name}/policies/iam.managed.disableServiceAccountKeyUpload"
  parent = google_folder.ynab.name

  spec {
    rules {
      enforce = "TRUE"
    }
  }

  depends_on = [google_project_service.bootstrap]
}

resource "google_org_policy_policy" "storage_public_access_prevention" {
  provider = google.orgpolicy

  name   = "${google_folder.ynab.name}/policies/storage.publicAccessPrevention"
  parent = google_folder.ynab.name

  spec {
    rules {
      enforce = "TRUE"
    }
  }

  depends_on = [google_project_service.bootstrap]
}

resource "google_org_policy_policy" "storage_uniform_access" {
  provider = google.orgpolicy

  name   = "${google_folder.ynab.name}/policies/storage.uniformBucketLevelAccess"
  parent = google_folder.ynab.name

  spec {
    rules {
      enforce = "TRUE"
    }
  }

  depends_on = [google_project_service.bootstrap]
}

resource "google_monitoring_notification_channel" "budget_email" {
  for_each = local.projects

  project      = google_project.ynab[each.key].project_id
  display_name = "YNAB budget alerts"
  type         = "email"
  labels = {
    email_address = var.budget_email
  }

  depends_on = [google_project_service.bootstrap]
}

resource "google_billing_budget" "project" {
  provider = google.budgets
  for_each = local.projects

  billing_account = var.billing_account_id
  display_name    = "${each.value.name} monthly budget"

  budget_filter {
    projects = ["projects/${google_project.ynab[each.key].number}"]
  }

  amount {
    specified_amount {
      currency_code = "DKK"
      units         = tostring(var.monthly_budget_dkk)
    }
  }

  threshold_rules {
    threshold_percent = 0.5
  }

  threshold_rules {
    threshold_percent = 0.9
  }

  threshold_rules {
    threshold_percent = 1.0
  }

  all_updates_rule {
    monitoring_notification_channels = [
      google_monitoring_notification_channel.budget_email[each.key].id,
    ]
    disable_default_iam_recipients = true
  }

  depends_on = [google_project_service.bootstrap]
}
