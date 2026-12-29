📋 PROMPT — Build the yubi-kfuse-alert-dashboard-tf repository

Build a Terraform repository for managing Grafana alert rules only (no Prometheus-operator, no CloudWatch alarms, no Datadog — this is purely the grafana/grafana Terraform provider, creating grafana_folder, grafana_rule_group, grafana_contact_point, grafana_mute_timing, and grafana_message_template resources). The alert rules query a Prometheus-compatible data source that is already configured in each Grafana instance; we pass its datasource_uid as input. All PromQL expressions live inside Grafana rule groups, not outside.

1. Repo layout

.
├── providers.tf        # grafana (grafana/grafana v4.0.1) + aws v6.0.0, S3 backend
├── data.tf             # reads Grafana API key JSON from AWS Secrets Manager
├── main.tf             # wires every module, each guarded by contains(var.enabled_modules, "<name>")
├── variables.tf        # one big file; every module's input var declared here
├── README.md           # service/alert catalog
├── modules/            # one folder per alert family — see §3
└── products/           # tfvars-only, grouped by org/region/env/product-workspace — see §4

2. Root files

providers.tf — Terraform >= 1.10.4; require grafana/grafana 4.0.1 and hashicorp/aws 6.0.0; empty backend "s3" {} (filled per workspace via -backend-config=backend.tfvars); configure provider "grafana" with url = var.grafana_url and auth = local.grafana_api_key.

data.tf — data "aws_secretsmanager_secret_version" "grafana_auth" { secret_id = var.grafana_secret_name }, then locals { grafana_api_json = jsondecode(...secret_string); grafana_api_key = local.grafana_api_json.api_key }.

main.tf — declare one module block per alert family. Each module:
- source = "./modules/<name>"
- depends_on = [module.notifications] (so contact point exists first)
- passes team_name, product, environments, random_suffix, datasource_uid, contact_point_name, plus its own alert maps
- sets providers = { grafana = grafana }
- gates itself with count = contains(var.enabled_modules, "<slug>") ? 1 : 0

The modules to wire up: kafka, k8s_alerts (→ modules/kubernetes), lb_alerts (→ modules/loadbalancer), rds_alerts, sqs_alerts, ses_alerts, notifications, api_alerts (→ modules/apigateway), lambda_alerts, endpoints_alerts (→ modules/endpoint_monitoring), grpc_endpoints_alerts (→ modules/grpc_endpoint_monitoring), custom_queries, redis_alerts, ssl_alerts, karpenter_alerts, message_template.

Also include a removed { from = module.notifications.grafana_message_template.all_alerts_subject; lifecycle { destroy = false } } to safely detach the legacy template without deletion.

variables.tf — one declaration per root input:
- Globals: enabled_modules (set of strings, defaults to the full list), team_name, product, environments, random_suffix, datasource_uid, grafana_url, grafana_secret_name, contact_point_name, default_datasource (default "Prometheus").
- contact_points = map(object({ type=string, url=optional(string), addresses=optional(list(string)) })).
- teams_mute_config = map(object({ name, times=list(object({start,end})), weekdays=list(string), location })) default {}.
- message_templates = map(object({ content=string })) default {}.
- For every alert family: a map(object({ warning={threshold,duration}, critical={threshold,duration}, labels=map(object({value,operator})), interval_seconds=optional(string,"60"), pending_period=optional(string,"0s"), keep_firing_for=optional(string,"0"), mute_timings=optional(list(string),[]) })) with default = {}. Example variable names (the full set):
  - Kafka: kafka_lag, kafka_partition_offline, kafka_cpu, kafka_applogs_disk, kafka_datalogs_disk, kafka_root_disk, kafka_memory_usage, kafka_partition_count, kafka_under_replicated.
  - Kubernetes: k8s_pod_cpu, k8s_pod_memory, k8s_pod_restarts, crashloopbackoff, failed_state, deployments_lesser_replicas, imagepullbackoff, statefulsets_lesser_replicas, daemonsets_lesser_replicas, agent_collector, PV_Usage, generic_pv_usage, Pinot_controller, Pinot_realtime_consumption, Realtime_server_PV_Usage, pinot_segments, k8s_node_cpu, k8s_node_memory, k8s_node_disk_usage, k8s_container_cpu, k8s_container_memory, pod_failed, terminated_errors, oomkilled_containers, evicted_containers, pdb_healthy, cpu_hpafailure, memory_hpafailure, node_conditions, node_not_ready.
  - Load Balancer / NLB: lb_latency, lb_request_rate, lb_5xx_errors, lb_4xx_errors, lb_healthy_hosts, lb_unhealthy_hosts, lb_surge_queue, lb_spillover_count, nlb_active_flow_count, nlb_new_flow_count.
  - RDS: rds_cpu, rds_memory, rds_connections, rds_diskusage, rds_aurora_diskusage, rds_WriteIOPS, rds_ReadIOPS, rds_TransactionLogsDiskUsage, rds_ReplicationSlotDiskUsage, rds_OldestReplicationSlotLag, rds_ReplicaLag, rds_read_latency, rds_write_latency, rds_dbload_cpu, rds_swap_usage.
  - SQS: sqs_queue_age, sqs_queue_size.
  - API Gateway: error_5xx, error_4xx, execution_error, count_metric, latency_metric.
  - Lambda: lambda_invocations, lambda_throttles, lambda_errors, lambda_duration.
  - Endpoint / gRPC monitoring: endpoint_configs, grpc_configs.
  - Custom queries: custom_alerts — richer shape:
hcl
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
  - Redis: redis_memory_usage, redis_cache_hit_rate, redis_cpu_utilization, redis_curr_connections, redis_database_memory_usage_percentage, redis_network_bytesin, redis_network_bytesout, redis_latency.
  - SSL / SES / Karpenter: ssl_cert_expiry; ses_bounce_rate, ses_complaint_rate, ses_send_quota; karpenter_scheduler_queue_depth, karpenter_pods_startup_duration_p95, karpenter_disruption_failures, karpenter_nodepool_exhaustion, karpenter_cloudprovider_errors, karpenter_interruption_spikes, karpenter_leader_election, karpenter_reconciliation_latency_p99.

3. modules/ — one folder per alert family

Every module has: providers.tf (re-declares grafana/grafana 4.0.1), a variables.tf (re-declares its inputs including the generic ones: team_name, product, environments, random_suffix, datasource_uid, contact_point_name), and an alerts.tf (or main.tf).

Shared alert pattern used by every rule (kafka, rds, sqs, lb, k8s, endpoint, etc.):

1. Create one grafana_folder per module: title = "${team_name}-${product}-${environments}-${random_suffix}-<module>-alerts".
2. One grafana_rule_group per alert key; for_each = length(keys(var.<alert_map>)) > 0 ? toset([var.environments]) : toset([]); org_id = 1; folder_uid = grafana_folder....uid; interval_seconds = values(var.<alert_map>)[0].interval_seconds; disable_provenance = true where appropriate.
3. dynamic "rule" iterates a flatten([...]) that emits two entries per alert — one severity = "warning", one severity = "critical" — each carrying expr_template, threshold, duration, operator, labels, pending_period, keep_firing_for, mute_timings.
4. Inside content {} each rule has:
   - for = rule.value.pending_period, keep_firing_for = rule.value.keep_firing_for
   - name = "${env}_${name_suffix}_${severity}_for_${instance_key}_${rule.key}"
   - condition = "C", no_data_state = "OK", exec_err_state = "KeepLast", is_paused = false
   - annotations with summary, description (substitute {{threshold}} and {{pending_period}} via nested replace(...)), threshold, pending_period
   - labels = { combined_label = "${team_name}-${product}-${env}-${random_suffix}" } (custom_queries additionally merges extra_labels + severity/alert_name/environment)
   - Three data {} blocks, exactly this chain:
     - A — PromQL query against var.datasource_uid, editorMode = "builder", format = "table", range = true, with expr = replace(replace(expr_template, "{{labels}}", join(",", [for k,v in labels : "${k}${v.operator}\"${v.value}\""])), "{{duration}}", duration). relative_time_range { from = 600, to = 0 } (custom_queries uses rule.value.lookback_seconds instead of 600).
     - B — Grafana expression datasource_uid = "__expr__", type = "reduce", expression = "A", reducer "last" (custom_queries: rule.value.reducer).
     - C — Grafana expression, type = "threshold", expression = "B", evaluator.params = [threshold], evaluator.type = operator.
   - notification_settings { contact_point = var.contact_point_name; group_wait = "30s"; group_interval = "5m"; repeat_interval = "4h"; mute_timings = rule.value.mute_timings; group_by = [alertname, grafana_folder, dbinstanceidentifier, dbname, queue_name, elb_name, kafka_topic, topic, consumer_group, cluster_name, kube_cluster_name, kube_namespace, pod_name, service, environment, functionname, apiname, url, …] } (custom_queries' group_by also includes Temporal labels namespace, task_queue, temporal_namespace, temporal_task_queue, task_type, temporal_workflow_type, worker_type, plus lender_api_name, agreement_id, client_name, state_name, task_name, partnership_id — and uses group_wait = "15s", group_interval = "1m").

Per-module PromQL expressions (keep these verbatim — they are the contract with the metrics we scrape):

| Module file                              | Alert key                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          | expr_template                                                                                                                                                                                                                                                                                                                                                          |
|------------------------------------------|------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| modules/kafka/alerts.tf                  | kafka_lag                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          | avg by (consumer_group, cluster_name, topic) (avg_over_time(aws_kafka_max_offset_lag{{{labels}}}[{{duration}}]))                                                                                                                                                                                                                                                       |
|                                          | kafka_partition_offline                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            | avg by ( cluster_name)(avg_over_time(aws_kafka_offline_partitions_count{{{labels}}}[{{duration}}]))                                                                                                                                                                                                                                                                    |
|                                          | kafka_cpu                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          | avg by (cluster_name,broker_id) (avg_over_time(aws_kafka_cpu_system{{{labels}}}[{{duration}}]))                                                                                                                                                                                                                                                                        |
|                                          | kafka_datalogs_disk                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                | avg by(broker_id, cluster_name) (avg_over_time(aws_kafka_kafka_data_logs_disk_used{{{labels}}}[{{duration}}]))                                                                                                                                                                                                                                                         |
|                                          | kafka_applogs_disk                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 | avg by(broker_id, cluster_name) (avg_over_time(aws_kafka_kafka_app_logs_disk_used{{{labels}}}[{{duration}}]))                                                                                                                                                                                                                                                          |
|                                          | kafka_root_disk                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    | avg by(broker_id, cluster_name) (avg_over_time(aws_kafka_root_disk_used{{{labels}}}[{{duration}}]))                                                                                                                                                                                                                                                                    |
|                                          | kafka_partition_count                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              | avg by (cluster_name) (avg_over_time(aws_kafka_global_partition_count{{{labels}}}[{{duration}}]))                                                                                                                                                                                                                                                                      |
|                                          | kafka_memory_usage                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 | avg by (broker_id, cluster_name) (avg_over_time(aws_kafka_memory_used{{{labels}}}[{{duration}}]))                                                                                                                                                                                                                                                                      |
|                                          | kafka_under_replicated                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             | sum by (cluster_name) (avg_over_time(aws_kafka_under_replicated_partitions{{{labels}}}[{{duration}}])) (uses warning_pending_period / critical_pending_period instead of one pending_period)                                                                                                                                                                           |
| modules/rds/alerts.tf                    | rds_cpu                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            | avg by (dbinstanceidentifier)(avg_over_time(aws_rds_cpuutilization{{{labels}}}[{{duration}}]))                                                                                                                                                                                                                                                                         |
|                                          | rds_memory                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         | avg by (dbinstanceidentifier)(avg_over_time(aws_rds_freeable_memory{{{labels}}}[{{duration}}])) (lt)                                                                                                                                                                                                                                                                   |
|                                          | rds_connections                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    | avg by (dbinstanceidentifier)(avg_over_time(aws_rds_database_connections{{{labels}}}[{{duration}}]))                                                                                                                                                                                                                                                                   |
|                                          | rds_diskusage                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      | 100 - (avg_over_time(aws_rds_free_storage_space{{{labels}}}[{{duration}}]) / avg_over_time(aws_rds_allocated_storage{{{labels}}}[{{duration}}]) * 100)                                                                                                                                                                                                                 |
|                                          | rds_WriteIOPS / rds_ReadIOPS / rds_read_latency / rds_write_latency / rds_ReplicaLag / rds_OldestReplicationSlotLag / rds_ReplicationSlotDiskUsage / rds_TransactionLogsDiskUsage / rds_aurora_diskusage / rds_dbload_cpu / rds_swap_usage                                                                                                                                                                                                                                                                                                                                         | the matching aws_rds_* metric averaged over {{duration}}                                                                                                                                                                                                                                                                                                               |
| modules/sqs/alerts.tf                    | sqs_queue_size                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     | avg by (queue_name)(avg_over_time(aws_sqs_approximate_number_of_messages_visible{{{labels}}}[{{duration}}]))                                                                                                                                                                                                                                                           |
|                                          | sqs_queue_age                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      | avg by (queue_name)(avg_over_time(aws_sqs_approximate_age_of_oldest_message{{{labels}}}[{{duration}}]))                                                                                                                                                                                                                                                                |
| modules/loadbalancer/alerts.tf           | lb_latency, lb_4xx_errors, lb_5xx_errors, lb_healthy_hosts (lt), lb_unhealthy_hosts, lb_surge_queue, lb_spillover_count, lb_request_rate, nlb_active_flow_count, nlb_new_flow_count                                                                                                                                                                                                                                                                                                                                                                                                | the matching aws_applicationelb_* / aws_networkelb_* metric                                                                                                                                                                                                                                                                                                            |
| modules/kubernetes/alerts.tf             | k8s_pod_cpu, k8s_pod_memory, k8s_pod_restarts, crashloopbackoff, failed_state, deployments_lesser_replicas, imagepullbackoff, statefulsets_lesser_replicas, daemonsets_lesser_replicas, agent_collector, PV_Usage, generic_pv_usage, Pinot_controller, Pinot_realtime_consumption, Realtime_server_PV_Usage, pinot_segments, k8s_node_cpu, k8s_node_memory, k8s_node_disk_usage, k8s_container_cpu, k8s_container_memory, pod_failed, terminated_errors, oomkilled_containers, evicted_containers, pdb_healthy, cpu_hpafailure, memory_hpafailure, node_not_ready, node_conditions | kube_* / container_* PromQL (e.g. rate(kube_pod_container_status_restarts_total{{{labels}}}[{{duration}}]), kube_pod_container_status_waiting_reason{reason="CrashLoopBackOff",{{labels}}}, 100 * sum by (persistentvolumeclaim)(kubelet_volume_stats_used_bytes{{{labels}}}) / sum by (persistentvolumeclaim)(kubelet_volume_stats_capacity_bytes{{{labels}}}), etc.) |
| modules/apigateway/main.tf               | error_4xx, error_5xx, execution_error, count_metric, latency_metric                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                | matching aws_apigateway_* metric grouped by apiname                                                                                                                                                                                                                                                                                                                    |
| modules/lambda/main.tf                   | lambda_invocations, lambda_throttles, lambda_errors, lambda_duration                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               | matching aws_lambda_* metric grouped by functionname                                                                                                                                                                                                                                                                                                                   |
| modules/endpoint_monitoring/main.tf      | endpoint_configs (critical only)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   | min_over_time(network_http_can_connect{{{labels}}}[{{duration}}]) with operator = "eq", threshold 0 ⇒ fires when endpoint is down. One rule per entry (no warning/critical split).                                                                                                                                                                                     |
| modules/grpc_endpoint_monitoring/main.tf | grpc_configs                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                       | min_over_time(grpc_health_status{{{labels}}}[{{duration}}]) same pattern as HTTP endpoints                                                                                                                                                                                                                                                                             |
| modules/redis/main.tf                    | redis_memory_usage, redis_cache_hit_rate, redis_cpu_utilization, redis_curr_connections, redis_database_memory_usage_percentage, redis_latency, redis_network_bytesin, redis_network_bytesout                                                                                                                                                                                                                                                                                                                                                                                      | matching aws_elasticache_* metric                                                                                                                                                                                                                                                                                                                                      |
| modules/ses/alerts.tf                    | ses_bounce_rate, ses_complaint_rate, ses_send_quota                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                | matching aws_ses_* metric                                                                                                                                                                                                                                                                                                                                              |
| modules/ssl/main.tf                      | ssl_cert_expiry                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    | (ssl_cert_not_after{{{labels}}} - time()) / 86400 with lt threshold = days                                                                                                                                                                                                                                                                                             |
| modules/karpenter/main.tf                | the 8 karpenter_* alerts above                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     | matching karpenter_* PromQL (queue depth, pod startup p95, disruption failures, nodepool exhaustion, cloudprovider errors, interruption rate, leader election, p99 reconcile latency)                                                                                                                                                                                  |

modules/custom_queries/main.tf is the generic escape hatch — it ingests whatever expr_template the user supplies (fully-formed PromQL, no {{labels}} or {{duration}} substitution; extra_labels are merged into rule labels; reducer and lookback_seconds are configurable). This is how teams add one-off alerts (StarRocks, Debezium, JVM, Temporal, Kafka Connect, etc.) without touching any module.

modules/notifications/ — three files:
- contact_points.tf: one grafana_contact_point "combined_contact_point" with name = var.contact_point_name, containing three dynamic blocks (slack, email, webhook) that fan out over var.contact_points filtered by type. Also grafana_mute_timing "team_mute_timing" { for_each = var.teams_mute_config; ... intervals { dynamic "times" {...}; weekdays; location } }.
- variables.tf: contact_point_name, contact_points, teams_mute_config.
- notification_policies.tf: leave commented out / empty — routing is done per-rule via notification_settings.contact_point, not via a root notification policy.

modules/message_template/ — main.tf with a single grafana_message_template "templates" { for_each = var.message_templates; name = each.key; template = each.value.content; disable_provenance = true; lifecycle { prevent_destroy = true; ignore_changes = all } }. Managed by devops-coe, one workspace per Grafana org (under products/devops-coe/message-template/<org>/).

4. products/ — one workspace per org / region / env / product

Structure: products/<org>/<region>/<env>/<product>/{backend.tfvars, terraform.tfvars}. Examples of orgs that already live here: yubi, yubione, yubimarkets, yucollect, spocto, accumn, aspero-capl, aspero-cspl, sbi, idbi, dataproducts, platform-coe, devops-coe, custom_queries, testing. Each workspace is applied independently: terraform init -backend-config=backend.tfvars && terraform apply -var-file=terraform.tfvars.

backend.tfvars — S3 remote state:
hcl
bucket         = "dso-yubi-tf-state-files"
key            = "<org>/<region>/<env>/<product>/alerts/terraform.tfstate"
region         = "ap-south-1"
encrypt        = true
dynamodb_table = "dso-devops-terraform-state-lock"

terraform.tfvars — a workspace picks only the modules it needs via enabled_modules, then provides maps for exactly those modules.

SAMPLE workspace — products/yubi/ap-south-1/prd/loanos-de-platform/terraform.tfvars (reproduce verbatim as the canonical custom_queries example — it enables only notifications + custom_queries and defines Debezium/Kafka-Connect/StarRocks/JVM alerts):

hcl
team_name           = "yubi"
product             = "loanos-de-platform"
environments        = "prd"
random_suffix       = "app-ap-south-1"
datasource_uid      = "P09C4D52DEC9B98E6"
grafana_url         = "https://grafana-prd-kfuse.dso.credavenue.io"
grafana_secret_name = "/devops/kfuse-dashboard/yubi-prd"
enabled_modules     = ["notifications", "custom_queries"]

contact_point_name = "yubi-loanos-de-platform-prd-app-ap-south-1"

contact_points = {
  "email-de-platform" = {
    type      = "email"
    addresses = ["surya.srinivasan@go-yubi.com", "mahesh.markapuram@go-yubi.com", "uday.kumar@go-yubi.com"]
  }
  "zenduty-de-platform" = {
    type = "webhook"
    url  = "https://events.zenduty.com/integration/.../"
  }
  "loanos-de-platform-channel" = {
    type = "slack"
    url  = "https://hooks.slack.com/services/..."
  }
}

custom_alerts = {
  source_wal_oplog_lag_high = {
    expr_template     = "min_over_time((max by (server)(debezium_milliseconds_behind_source))[15m:])"
    alert_description = "Source WAL/oplog lag high (> {{threshold}} ms behind source)"
    lookback_seconds  = 900
    extra_labels      = { prod_de_platform_alerts = "true" }
    warning = { threshold = 300000, duration = "15m", operator = "gt" }
  }
  sink_total_lag_high = {
    expr_template     = "min_over_time((sum by (connector)(clamp_min(kafka_connect_sink_consumer_records_lag, 0)))[15m:])"
    alert_description = "Sink total consumer lag high (> {{threshold}} records)"
    lookback_seconds  = 900
    extra_labels      = { prod_de_platform_alerts = "true" }
    warning = { threshold = 100000, duration = "15m", operator = "gt" }
  }
  heap_pressure = {
    expr_template     = "min_over_time((( max(jvm_heap_used_bytes) ) / ( max(jvm_heap_max_bytes) ))[10m:])"
    alert_description = "JVM heap pressure high (> {{threshold}} used/max ratio)"
    lookback_seconds  = 600
    extra_labels      = { prod_de_platform_alerts = "true" }
    warning = { threshold = 0.9, duration = "10m", operator = "gt" }
  }
  source_connector_disconnected = {
    expr_template     = "max_over_time((min by (server)(debezium_connected))[5m:])"
    alert_description = "Debezium source connector disconnected (< {{threshold}})"
    lookback_seconds  = 300
    extra_labels      = { prod_de_platform_alerts = "true" }
    critical = { threshold = 1, duration = "5m", operator = "lt" }
  }
  connector_not_running = {
    expr_template     = "max_over_time((max by (connector)(kafka_connect_connector_running_task_count))[5m:])"
    alert_description = "Kafka Connect connector not running (< {{threshold}} running tasks)"
    lookback_seconds  = 300
    extra_labels      = { prod_de_platform_alerts = "true" }
    critical = { threshold = 1, duration = "5m", operator = "lt" }
  }
  starrocks_routine_load_paused = {
    expr_template     = "min_over_time((sum(increase(starrocks_fe_routine_load_paused[15m])))[5m:])"
    alert_description = "StarRocks routine load paused (> {{threshold}})"
    lookback_seconds  = 300
    extra_labels      = { prod_de_platform_alerts = "true" }
    critical = { threshold = 0, duration = "5m", operator = "gt" }
  }
  sink_stalled = {
    expr_template     = "sum by (connector)(kafka_connect_sink_consumer_records_lag) > 0 and sum by (connector)(rate(kafka_connect_sink_record_send_rate[10m])) == 0"
    alert_description = "Sink stalled: lag present but zero send rate (> {{threshold}})"
    lookback_seconds  = 900
    extra_labels      = { prod_de_platform_alerts = "true" }
    critical = { threshold = 0, duration = "15m", operator = "gt" }
  }
}

Other workspaces follow the same shape but may enable different modules:
- products/yubi/ap-south-1/prd/devops/ enables ["notifications","k8s_alerts","endpoints_alerts","custom_queries"] and populates k8s_pod_cpu, k8s_pod_memory, and endpoint_configs (one block per URL, labels = { url = { value = "https://...health", operator = "=~" } }, pending_period = "180s").
- products/yubi/ap-south-1/prd/kafka/ enables ["notifications","kafka"] and populates kafka_root_disk, kafka_applogs_disk, kafka_datalogs_disk, etc. with labels = { envtype, cluster_name, aws_account }.
- products/devops-coe/message-template/<org>/ enables only ["message_template"], sets message_templates = { "all_alerts_subject_template" = { content = <<-EOT ... EOT } }, and passes placeholder values for the required globals (datasource_uid = "placeholder", contact_points = {}).
- Night-mute example (spocto): add a teams_mute_config = { spocto_night_mute_callplus = { name = "spocto_night_mute_callplus", times = [{start="00:00",end="07:00"}, {start="22:00",end="24:00"}], weekdays = ["monday",…,"sunday"], location = "Asia/Kolkata" } } and reference it in any alert's mute_timings = ["spocto_night_mute_callplus"].

Grafana URL / secret matrix (for picking grafana_url + grafana_secret_name per workspace):

| Org                   | URL                                         | Secret                                                                     |
|-----------------------|---------------------------------------------|----------------------------------------------------------------------------|
| yubi / spocto nonprod | https://grafana-kfuse.dso.credavenue.io     | /devops/kfuse-dashboard/yubi-nonprd, /devops/kfuse-dashboard/spocto-nonprd |
| yubi / spocto prod    | https://grafana-prd-kfuse.dso.credavenue.io | /devops/kfuse-dashboard/yubi-prd, /devops/kfuse-dashboard/spocto-prd       |
| Accumn                | https://grafana-kfuse.accumn.co             | /devops/kfuse-dashboard/accumn-prd                                         |
| Aspero                | https://grafana-kfuse.aspero.co.in          | /devops/kfuse-dashboard/aspero-prd                                         |
| SBI                   | https://grafana-kfuse-sbi.uat.colending.sbi | /devops/kfuse-dashboard/sbi-prd                                            |
| Spocto GCP            | https://grafana-kfuse-gcp.spocto.in         | /devops/kfuse-dashboard/spocto-gcp-prd                                     |

5. Naming / labeling conventions (non-negotiable)

- contact_point_name must be "${team_name}-${product}-${environments}-${random_suffix}" — the modules use this exact string as the Grafana contact-point reference.
- Every rule stamps a combined_label = "${team_name}-${product}-${env}-${random_suffix}" label, which notification policies and routing filter on.
- Folder names are "${team_name}-${product}-${environments}-${random_suffix}-<module>-alerts" — this keeps each workspace's rules isolated in Grafana UI.
- Every tfvars workspace gets its own S3 state key: <org>/<region>/<env>/<product>/alerts/terraform.tfstate.

6. README

Write README.md as a service catalog (RDS, SQS, k8s, Load Balancers, Kafka, custom) with threshold tables, and products/readme.md as the tfvars author guide (how to find labels in Grafana Explore, the tfvars shape per service, the URL/secret matrix, contact-point rules).

Deliver a terraform fmt-clean repo with terraform validate passing against Terraform ≥ 1.10.4.

---

That single block is the whole brief — the module catalog, the exact PromQL templates, the shared A→B→C rule pattern, the notification/mute/message-template design, the tfvars shape, naming conventions, and one real loanos-de-platform tfvars as the working sample. Paste it into a new chat and the model has everything it needs to regenerate the repo.
