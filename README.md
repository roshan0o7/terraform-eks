📋 PROMPT — Build a Terraform repository for managing Grafana alerts
Build a Terraform repository whose only job is to manage Grafana alert rules using the grafana/grafana Terraform provider (v4.0.1). It does not manage Prometheus-operator rules, CloudWatch alarms, Datadog monitors, or anything else — every alert is a grafana_rule_group inside a grafana_folder, routed through a grafana_contact_point, optionally silenced by a grafana_mute_timing, and optionally subject-formatted by a grafana_message_template. The PromQL in each rule queries a Prometheus-compatible datasource that already exists inside Grafana; its datasource_uid is passed in as a variable.
1. Repo layout
.
├── providers.tf        # grafana (grafana/grafana v4.0.1) + aws v6.0.0, S3 backend
├── data.tf             # reads Grafana API key from AWS Secrets Manager
├── main.tf             # wires every module, each gated by enabled_modules
├── variables.tf        # all root inputs
├── README.md           # service/alert catalog
├── modules/            # one folder per alert family
└── products/           # tfvars-only workspaces, one per env/product
2. Grafana URL and API key — how they are stored and accessed
URL — var.grafana_url is a plain string passed per workspace in terraform.tfvars. Each Grafana instance (one per environment / tenant) gets its own URL; the workspace selects which one it points at.
API key / auth token — never written in tfvars or committed. Stored as a JSON secret in AWS Secrets Manager; the secret's name is passed in as var.grafana_secret_name. The secret payload is:
{ "api_key": "<grafana-service-account-token>" }
Access flow in data.tf:
data "aws_secretsmanager_secret_version" "grafana_auth" {
  secret_id = var.grafana_secret_name
}
locals {
  grafana_api_json = jsondecode(data.aws_secretsmanager_secret_version.grafana_auth.secret_string)
  grafana_api_key  = local.grafana_api_json.api_key
}
Then in providers.tf:
provider "grafana" {
  url  = var.grafana_url
  auth = local.grafana_api_key
}
The IAM role that runs terraform apply needs secretsmanager:GetSecretValue on that secret. Rotating the key is a secret-value update; no Terraform change required.
(Alternative sources that fit the same shape: HashiCorp Vault via the vault_generic_secret data source, SSM Parameter Store via aws_ssm_parameter, or a TF_VAR_grafana_api_key env var in CI — but do not put the key in tfvars, a .tf file, or state-visible locations.)
3. Root files
providers.tf — Terraform >= 1.10.4; require grafana/grafana 4.0.1 and hashicorp/aws 6.0.0; empty backend "s3" {} (filled per workspace via -backend-config=backend.tfvars).
main.tf — one module block per alert family. Each:
source = "./modules/<name>"
depends_on = [module.notifications]
passes team_name, product, environments, random_suffix, datasource_uid, contact_point_name, plus its own alert map(s)
sets providers = { grafana = grafana }
gates itself with count = contains(var.enabled_modules, "<slug>") ? 1 : 0
Module slugs to wire: notifications, kafka, k8s_alerts (→ modules/kubernetes), lb_alerts (→ modules/loadbalancer), rds_alerts, sqs_alerts, ses_alerts, api_alerts (→ modules/apigateway), lambda_alerts, endpoints_alerts (→ modules/endpoint_monitoring), grpc_endpoints_alerts (→ modules/grpc_endpoint_monitoring), custom_queries, redis_alerts, ssl_alerts, karpenter_alerts, message_template.
variables.tf — declares:
Globals: enabled_modules (set of strings, default = full list), team_name, product, environments, random_suffix, datasource_uid, grafana_url, grafana_secret_name, contact_point_name.
contact_points = map(object({ type=string, url=optional(string), addresses=optional(list(string)) })) — type is slack / email / webhook.
teams_mute_config = map(object({ name, times=list(object({start,end})), weekdays=list(string), location })) default {}.
message_templates = map(object({ content=string })) default {}.
For every alert family, a map(object({ warning={threshold,duration}, critical={threshold,duration}, labels=map(object({value,operator})), interval_seconds=optional(string,"60"), pending_period=optional(string,"0s"), keep_firing_for=optional(string,"0"), mute_timings=optional(list(string),[]) })) with default = {}.
Custom queries uses a richer shape:
map(object({
  expr_template     = string
  alert_description = string
  warning           = optional(object({threshold=number, duration=string, operator=string}))
  critical          = optional(object({threshold=number, duration=string, operator=string}))
  interval_seconds  = optional(string, "60")
  pending_period    = optional(string, "0s")
  keep_firing_for   = optional(string, "0")
  mute_timings      = optional(list(string), [])
  reducer           = optional(string, "last")
  lookback_seconds  = optional(number, 600)
  extra_labels      = optional(map(string), {})
}))
4. modules/ — one folder per alert family
Every module has providers.tf (re-declares grafana/grafana 4.0.1), variables.tf, and an alerts.tf (or main.tf). The alert families and their PromQL templates:
Module
Alert keys
expr_template (grouped by, over {{duration}}, filtered by {{labels}})
modules/kafka
kafka_lag, kafka_partition_offline, kafka_cpu, kafka_applogs_disk, kafka_datalogs_disk, kafka_root_disk, kafka_memory_usage, kafka_partition_count, kafka_under_replicated
aws_kafka_max_offset_lag, aws_kafka_offline_partitions_count, aws_kafka_cpu_system, aws_kafka_kafka_app_logs_disk_used, aws_kafka_kafka_data_logs_disk_used, aws_kafka_root_disk_used, aws_kafka_memory_used, aws_kafka_global_partition_count, aws_kafka_under_replicated_partitions
modules/rds
rds_cpu, rds_memory, rds_connections, rds_diskusage, rds_aurora_diskusage, rds_WriteIOPS, rds_ReadIOPS, rds_TransactionLogsDiskUsage, rds_ReplicationSlotDiskUsage, rds_OldestReplicationSlotLag, rds_ReplicaLag, rds_read_latency, rds_write_latency, rds_dbload_cpu, rds_swap_usage
matching aws_rds_* metrics grouped by dbinstanceidentifier
modules/sqs
sqs_queue_size, sqs_queue_age
aws_sqs_approximate_number_of_messages_visible, aws_sqs_approximate_age_of_oldest_message
modules/loadbalancer
lb_latency, lb_request_rate, lb_5xx_errors, lb_4xx_errors, lb_healthy_hosts (lt), lb_unhealthy_hosts, lb_surge_queue, lb_spillover_count, nlb_active_flow_count, nlb_new_flow_count
matching aws_applicationelb_* / aws_networkelb_* metrics
modules/kubernetes
k8s_pod_cpu, k8s_pod_memory, k8s_pod_restarts, crashloopbackoff, failed_state, deployments_lesser_replicas, imagepullbackoff, statefulsets_lesser_replicas, daemonsets_lesser_replicas, agent_collector, PV_Usage, generic_pv_usage, Pinot_controller, Pinot_realtime_consumption, Realtime_server_PV_Usage, pinot_segments, k8s_node_cpu, k8s_node_memory, k8s_node_disk_usage, k8s_container_cpu, k8s_container_memory, pod_failed, terminated_errors, oomkilled_containers, evicted_containers, pdb_healthy, cpu_hpafailure, memory_hpafailure, node_not_ready, node_conditions
kube_* / container_* PromQL (e.g. rate(kube_pod_container_status_restarts_total[...]), kube_pod_container_status_waiting_reason{reason="CrashLoopBackOff"}, PVC usage ratio)
modules/apigateway
error_4xx, error_5xx, execution_error, count_metric, latency_metric
aws_apigateway_* grouped by apiname
modules/lambda
lambda_invocations, lambda_throttles, lambda_errors, lambda_duration
aws_lambda_* grouped by functionname
modules/endpoint_monitoring
endpoint_configs (critical only)
min_over_time(network_http_can_connect{{{labels}}}[{{duration}}]) with operator="eq", threshold 0 ⇒ fires when endpoint is down
modules/grpc_endpoint_monitoring
grpc_configs
min_over_time(grpc_health_status{{{labels}}}[{{duration}}]) same pattern
modules/redis
redis_memory_usage, redis_cache_hit_rate, redis_cpu_utilization, redis_curr_connections, redis_database_memory_usage_percentage, redis_latency, redis_network_bytesin, redis_network_bytesout
matching aws_elasticache_* metrics
modules/ses
ses_bounce_rate, ses_complaint_rate, ses_send_quota
matching aws_ses_* metrics
modules/ssl
ssl_cert_expiry
(ssl_cert_not_after{{{labels}}} - time()) / 86400 with lt threshold = days
modules/karpenter
karpenter_scheduler_queue_depth, karpenter_pods_startup_duration_p95, karpenter_disruption_failures, karpenter_nodepool_exhaustion, karpenter_cloudprovider_errors, karpenter_interruption_spikes, karpenter_leader_election, karpenter_reconciliation_latency_p99
matching karpenter_* metrics
modules/custom_queries
custom_alerts
Escape hatch — ingests a fully-formed PromQL expr_template as-is (no {{labels}} / {{duration}} substitution). Merges extra_labels into rule labels; reducer and lookback_seconds configurable per alert.
modules/notifications
contact points + mute timings
grafana_contact_point with dynamic slack / email / webhook blocks; grafana_mute_timing for each entry in teams_mute_config.
modules/message_template
message_templates
grafana_message_template with prevent_destroy = true and ignore_changes = all — subject-line templates, one per Grafana org.

5. Shared alert pattern (used by every family except custom_queries, notifications, message_template)
Create one grafana_folder per module: title = "${team_name}-${product}-${environments}-${random_suffix}-<module>-alerts".
One grafana_rule_group per alert key; for_each = length(keys(var.<alert_map>)) > 0 ? toset([var.environments]) : toset([]); org_id = 1; folder_uid = grafana_folder....uid; interval_seconds = values(var.<alert_map>)[0].interval_seconds.
dynamic "rule" iterates a flatten([...]) that emits two entries per alert — one severity = "warning", one severity = "critical" — each carrying expr_template, threshold, duration, operator, labels, pending_period, keep_firing_for, mute_timings.
Inside each content {}:
for = rule.value.pending_period, keep_firing_for = rule.value.keep_firing_for
name = "${env}_${name_suffix}_${severity}_for_${instance_key}_${rule.key}"
condition = "C", no_data_state = "OK", exec_err_state = "KeepLast", is_paused = false
annotations with summary, description (substitute {{threshold}} and {{pending_period}} via nested replace(...)), plus threshold and pending_period
labels = { combined_label = "${team_name}-${product}-${env}-${random_suffix}" }
Three data {} blocks, exactly this chain:
A — PromQL query against var.datasource_uid, editorMode = "builder", format = "table", range = true, with:
expr = replace(replace(expr_template,
  "{{labels}}",
  join(",", [for k,v in labels : "${k}${v.operator}\"${v.value}\""])),
  "{{duration}}", duration)
relative_time_range { from = 600, to = 0 } (custom_queries uses rule.value.lookback_seconds instead of 600).
B — datasource_uid = "__expr__", type = "reduce", expression = "A", reducer "last" (custom_queries: rule.value.reducer).
C — datasource_uid = "__expr__", type = "threshold", expression = "B", evaluator.params = [threshold], evaluator.type = operator.
notification_settings { contact_point = var.contact_point_name; group_wait = "30s"; group_interval = "5m"; repeat_interval = "4h"; mute_timings = rule.value.mute_timings; group_by = [...] } — group_by should include common routing labels: alertname, grafana_folder, dbinstanceidentifier, dbname, queue_name, elb_name, kafka_topic, topic, consumer_group, cluster_name, kube_cluster_name, kube_namespace, pod_name, service, environment, functionname, apiname, url.
6. products/ — one workspace per env/product
Structure: products/<env-or-tenant>/<region>/<env>/<product>/{backend.tfvars, terraform.tfvars}. Each workspace runs independently:
terraform init -backend-config=backend.tfvars
terraform apply -var-file=terraform.tfvars
backend.tfvars — S3 remote state:
bucket         = "<tf-state-bucket>"
key            = "<env>/<region>/<product>/alerts/terraform.tfstate"
region         = "<aws-region>"
encrypt        = true
dynamodb_table = "<tf-state-lock-table>"
terraform.tfvars — generic sample enabling only notifications + custom_queries:
team_name           = "<team>"
product             = "<product>"
environments        = "<env>"
random_suffix       = "<region-or-cluster-tag>"
datasource_uid      = "<grafana-datasource-uid>"
grafana_url         = "https://<grafana-host>"
grafana_secret_name = "<aws-secretsmanager-secret-name>"
enabled_modules     = ["notifications", "custom_queries"]


contact_point_name  = "<team>-<product>-<env>-<random_suffix>"


contact_points = {
  "email-primary" = {
    type      = "email"
    addresses = ["<owner@example.com>"]
  }
  "webhook-pager" = {
    type = "webhook"
    url  = "<pager-webhook-url>"
  }
  "slack-channel" = {
    type = "slack"
    url  = "<slack-incoming-webhook-url>"
  }
}


custom_alerts = {
  example_rate_too_high = {
    expr_template     = "sum by (service)(rate(my_metric_total[5m]))"
    alert_description = "Rate of my_metric too high (> {{threshold}}/s)"
    lookback_seconds  = 300
    extra_labels      = { team = "<team>" }
    warning  = { threshold = 10,  duration = "5m",  operator = "gt" }
    critical = { threshold = 100, duration = "5m",  operator = "gt" }
  }
}
A workspace that uses one of the typed modules (e.g. k8s_alerts) adds its map instead:
enabled_modules = ["notifications", "k8s_alerts"]


k8s_pod_cpu = {
  api_pods = {
    warning  = { threshold = 80, duration = "5m" }
    critical = { threshold = 90, duration = "5m" }
    labels = {
      kube_namespace    = { value = "<ns>",      operator = "=~" }
      kube_cluster_name = { value = "<cluster>", operator = "=~" }
      environment       = { value = "<env>",     operator = "=~" }
    }
    pending_period = "180s"
  }
}
A night-mute example:
teams_mute_config = {
  night_mute = {
    name     = "night_mute"
    times    = [{ start = "00:00", end = "07:00" }, { start = "22:00", end = "24:00" }]
    weekdays = ["monday","tuesday","wednesday","thursday","friday","saturday","sunday"]
    location = "Asia/Kolkata"
  }
}
Then any alert map entry can set mute_timings = ["night_mute"].
A message-template-only workspace:
enabled_modules    = ["message_template"]
team_name          = "placeholder"
product            = "placeholder"
environments       = "placeholder"
random_suffix      = "placeholder"
datasource_uid     = "placeholder"
contact_point_name = "placeholder"
contact_points     = {}


message_templates = {
  "all_alerts_subject_template" = {
    content = <<-EOT
      {{ define "Email.Subject" }}
      ...
      {{ end }}
    EOT
  }
}
7. Naming / labeling conventions (non-negotiable)
contact_point_name must equal "${team_name}-${product}-${environments}-${random_suffix}".
Every rule stamps combined_label = "${team_name}-${product}-${env}-${random_suffix}" for notification routing.
Folder names are "${team_name}-${product}-${environments}-${random_suffix}-<module>-alerts".
Each workspace has its own S3 state key, scoped as <env>/<region>/<product>/alerts/terraform.tfstate.
Deliver a terraform fmt-clean repo that passes terraform validate against Terraform ≥ 1.10.4, with:
A root README.md listing the alert families and their thresholds.
A products/readme.md explaining tfvars author workflow — how to discover available PromQL labels in Grafana Explore, the tfvars shape per module, how to set grafana_url and grafana_secret_name for each Grafana instance, and the contact-point naming rule.
---
That is the whole prompt: just the architecture, the module catalog, the shared rule pattern, the tfvars shape, and the URL-from-tfvars / API-key-from-AWS-Secrets-Manager contract — with everything organization-specific removed.
