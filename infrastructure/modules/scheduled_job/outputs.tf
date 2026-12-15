output "job_name" {
  description = "Cloud Run Job name."
  value       = google_cloud_run_v2_job.job.name
}

output "workflow_name" {
  description = "Workflow name."
  value       = google_workflows_workflow.workflow.name
}

output "scheduler_name" {
  description = "Scheduler job name."
  value       = google_cloud_scheduler_job.scheduler.name
}
