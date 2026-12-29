# Rebuild Prompts — Grafana Alerts Terraform Repository

Prompts for rebuilding a Terraform repository whose only job is managing Grafana alerts (rule groups, folders, contact points, mute timings, message templates) via the `grafana/grafana` provider.

**How to use:**

1. Paste **Part 1 — Master prompt** once at the start of a fresh Claude session.
2. Paste the tasks in **Part 2** one by one, in order. Only move to the next task after the current one's test step passes.
3. Use **Part 3 — Onboarding prompt** later, every time a new team or product needs a workspace.

All secrets, URLs, account IDs and team names are placeholders — fill them in per workspace. The pinned PromQL expressions below are the contract with the metrics scraped by your Prometheus-compatible datasource; do not change them unless the exporters change.

---

## PART 1 — Master prompt (paste once at session start)

```
You are helping me rebuild a Terraform repository whose ONLY purpose is to
manage Grafana alerts via the `grafana/grafana` Terraform provider. It does
not manage Prometheus-operator rules, CloudWatch alarms, Datadog monitors,
or any other alerting system. Every alert becomes a `grafana_rule_group`
inside a `grafana_folder`, routed through a `grafana_contact_point`,
optionally silenced by a `grafana_mute_timing`, and optionally subject-
formatted by a `grafana_message_template`. The PromQL in each rule queries
a Prometheus-compatible datasource that already exists inside Grafana; its
`datasource_uid` is passed in as a variable.

## Tech stack (pin these versions)

- Terraform >= 1.10.4
- Provider `grafana/grafana` = 4.0.1
- Provider `hashicorp/aws` = 6.0.0
- Remote state: S3 + DynamoDB lock table

## Repo layout

.
├── providers.tf        # grafana + aws providers, empty S3 backend
├── data.tf             # reads Grafana API key from AWS Secrets Manager
├── main.tf             # wires every module, gated by enabled_modules
├── variables.tf        # all root inputs
├── README.md           # service/alert catalog
├── modules/            # one folder per alert family (16 total)
└── products/           # tfvars-only workspaces, one per env/product

## The 16 modules and their slugs

| enabled_modules slug  | Folder                              | Purpose |
|-----------------------|-------------------------------------|---------|
| notifications         | modules/notifications               | Contact points + mute timings |
| message_template      | modules/message_template            | Shared subject templates |
| kafka                 | modules/kafka                       | MSK / Kafka cluster health |
| k8s_alerts            | modules/kubernetes                  | Pod / node / workload health |
| lb_alerts             | modules/loadbalancer                | ALB / NLB health |
| rds_alerts            | modules/rds                         | RDS / Aurora |
| sqs_alerts            | modules/sqs                         | SQS queues |
| ses_alerts            | modules/ses                         | SES reputation / quota |
| api_alerts            | modules/apigateway                  | API Gateway |
| lambda_alerts         | modules/lambda                      | Lambda functions |
| endpoints_alerts      | modules/endpoint_monitoring         | Synthetic HTTP checks |
| grpc_endpoints_alerts | modules/grpc_endpoint_monitoring    | Synthetic gRPC checks |
| redis_alerts          | modules/redis                       | ElastiCache Redis |
| ssl_alerts            | modules/ssl                         | Certificate expiry |
| karpenter_alerts      | modules/karpenter                   | Karpenter controller |
| custom_queries        | modules/custom_queries              | Escape hatch: arbitrary PromQL |

## How the parts connect

products/<env>/<region>/<env-tier>/<product>/terraform.tfvars
    └─► root module (main.tf + variables.tf)
            └─► module "<slug>" {...} if contains(var.enabled_modules, "<slug>")
                    └─► grafana_folder + grafana_rule_group(s)
                            └─► notification_settings.contact_point = var.contact_point_name
                                    └─► grafana_contact_point in modules/notifications
                                            └─► Slack / Email / Webhook

## Alert flow inside every rule

Every typed module (everything except `notifications`, `message_template`,
`custom_queries`) builds each rule with the same three `data {}` blocks:

  A: PromQL query against var.datasource_uid
       expr = replace(replace(expr_template,
                "{{labels}}", <joined from labels map>),
                "{{duration}}", <per-severity duration>)
       relative_time_range { from = 600, to = 0 }
  B: Grafana expression, type = "reduce", expression = "A", reducer = "last"
  C: Grafana expression, type = "threshold", expression = "B",
       evaluator.params = [threshold], evaluator.type = operator

Then notification_settings { contact_point = var.contact_point_name;
group_wait = "30s"; group_interval = "5m"; repeat_interval = "4h";
mute_timings = rule.value.mute_timings; group_by = [common routing labels] }.

## Integrations

- **Prometheus-compatible datasource** inside Grafana. We pass only its UID
  (`var.datasource_uid`); the datasource itself is provisioned outside this
  repo.
- **AWS Secrets Manager** stores the Grafana service-account token as JSON
  `{"api_key": "<token>"}`. The secret name is `var.grafana_secret_name`.
- **S3 + DynamoDB** for remote state, one state key per workspace:
  `<env>/<region>/<product>/alerts/terraform.tfstate`.
- **Slack / Email / Webhook (pager)** are the three contact-point types,
  fanned out dynamically from `var.contact_points`.

## Security

- Grafana token: never in tfvars or `.tf`. Lives in AWS Secrets Manager,
  read at plan/apply time by `data "aws_secretsmanager_secret_version"`.
  The IAM role running Terraform needs `secretsmanager:GetSecretValue` on
  that secret only.
- Webhook URLs (Slack, pager): live in `contact_points` inside tfvars.
  Treat tfvars as sensitive — commit to a private repo, review PRs.
- Remote state: S3 bucket must have encryption + bucket policy denying
  public access; DynamoDB table for state locking.
- No secrets ever written to `outputs` or printed in `annotations`.

## Deployment model

One Terraform workspace per product. Flow per workspace:

  cd products/<env>/<region>/<env-tier>/<product>
  terraform init -backend-config=backend.tfvars
  terraform plan  -var-file=terraform.tfvars   # review in PR
  terraform apply -var-file=terraform.tfvars   # after approval

Workspaces are independent — adding or breaking one does not affect others.

## Naming and labeling rules (non-negotiable)

- `contact_point_name` MUST equal
  "${team_name}-${product}-${environments}-${random_suffix}".
- Every rule stamps
  `combined_label = "${team_name}-${product}-${env}-${random_suffix}"`
  as a label for routing.
- Folder titles are
  "${team_name}-${product}-${environments}-${random_suffix}-<module>-alerts".
- State keys are "<env>/<region>/<product>/alerts/terraform.tfstate".
- Rule names are
  "${env}_${name_suffix}_${severity}_for_${instance_key}_${rule.key}".

## Working rules for you (Claude)

- Base everything on this master prompt and the task prompts I will paste
  one at a time. Do not invent metric names, labels, thresholds, or
  module slugs.
- When a task prompt pins a PromQL `expr_template`, reproduce it VERBATIM
  (including the double-brace `{{labels}}` and `{{duration}}` placeholders).
- Use placeholders (`<...>`) for anything secret or environment-specific.
- At the end of every task, run `terraform fmt -recursive` and
  `terraform validate` and report any errors before I move on.
- If a task prompt conflicts with this master prompt, STOP and ask me
  which wins. Do not silently resolve it.

Acknowledge this master prompt by listing the 16 module slugs back to me,
then wait for the first task.
```

---

## PART 2 — Task-by-task build (paste in order)

### Task 1 — Scaffold the repository

**Goal:** create the top-level directory structure and placeholder files so later tasks have somewhere to write to.

**Prerequisites:** master prompt pasted; working directory is empty or safe to initialize.

**Prompt to paste:**

```
Task 1 — Scaffold.

Create the following in the current directory:

- `.gitignore` with: `.terraform/`, `*.tfstate`, `*.tfstate.*`, `.terraform.lock.hcl`, `*.tfplan`, `crash.log`, `override.tf`, `override.tf.json`, `*_override.tf`, `*_override.tf.json`.
- Empty files (0 bytes or with a one-line header comment is fine):
  `providers.tf`, `data.tf`, `main.tf`, `variables.tf`.
- Empty directories (use a `.gitkeep` file so git tracks them):
  `modules/`, `products/`.
- A `README.md` skeleton with these H2 sections and nothing else inside
  them yet: "Purpose", "Repo layout", "Modules", "Workspaces", "How to add
  a new alert", "How to onboard a new product".

Do NOT create any module subdirectory or any tfvars yet — later tasks will.
```

**Expected output:** the files and empty folders above; nothing else.

**Test:** `ls -la` shows the files; `git init && git add . && git status` lists them without surprises.

---

### Task 2 — Root plumbing (providers, data, variables, main wiring)

**Goal:** define the provider versions, AWS Secrets Manager read, every root variable, and the wiring of all 16 modules — all gated by `enabled_modules`. No module internals yet.

**Prerequisites:** Task 1 done.

**Prompt to paste:**

```
Task 2 — Root plumbing.

Fill in these four files in the repo root:

### providers.tf

terraform {
  required_version = ">= 1.10.4"
  required_providers {
    grafana = { source = "grafana/grafana", version = "4.0.1" }
    aws     = { source = "hashicorp/aws",   version = "6.0.0" }
  }
  backend "s3" {}
}

provider "grafana" {
  url  = var.grafana_url
  auth = local.grafana_api_key
}

### data.tf

data "aws_secretsmanager_secret_version" "grafana_auth" {
  secret_id = var.grafana_secret_name
}

locals {
  grafana_api_json = jsondecode(data.aws_secretsmanager_secret_version.grafana_auth.secret_string)
  grafana_api_key  = local.grafana_api_json.api_key
}

### variables.tf

Declare, in this order:

1. Globals (all `type = string` unless stated):
   - `enabled_modules` = set(string), default = ["notifications","kafka","k8s_alerts","lb_alerts","rds_alerts","sqs_alerts","ses_alerts","api_alerts","lambda_alerts","endpoints_alerts","redis_alerts","custom_queries","ssl_alerts","grpc_endpoints_alerts","karpenter_alerts","message_template"]
   - `team_name`, `product`, `environments`, `random_suffix` (type = any),
     `datasource_uid`, `grafana_url`, `grafana_secret_name`, `contact_point_name`.
   - `default_datasource` string, default "Prometheus".

2. Notifications:
   - `contact_points = map(object({ type=string, url=optional(string), addresses=optional(list(string)) }))`.
   - `teams_mute_config = map(object({ name=string, times=list(object({start=string,end=string})), weekdays=list(string), location=string }))` default {}.
   - `message_templates = map(object({ content=string }))` default {}.

3. For EACH typed alert family listed below, declare a variable with this
   shape (default = {}):

     map(object({
       warning  = object({ threshold=number, duration=string })
       critical = object({ threshold=number, duration=string })
       labels   = map(object({ value=string, operator=string }))
       interval_seconds = optional(string, "60")
       pending_period   = optional(string, "0s")
       keep_firing_for  = optional(string, "0")
       mute_timings     = optional(list(string), [])
     }))

   The variable names (declare each one once):

   kafka_lag, kafka_partition_offline, kafka_cpu, kafka_applogs_disk,
   kafka_datalogs_disk, kafka_root_disk, kafka_memory_usage,
   kafka_partition_count, kafka_under_replicated,
   k8s_pod_cpu, k8s_pod_memory, k8s_pod_restarts, crashloopbackoff,
   failed_state, deployments_lesser_replicas, imagepullbackoff,
   statefulsets_lesser_replicas, daemonsets_lesser_replicas,
   agent_collector, PV_Usage, generic_pv_usage, Pinot_controller,
   Pinot_realtime_consumption, Realtime_server_PV_Usage, pinot_segments,
   k8s_node_cpu, k8s_node_memory, k8s_node_disk_usage, k8s_container_cpu,
   k8s_container_memory, pod_failed, terminated_errors,
   oomkilled_containers, evicted_containers, pdb_healthy, cpu_hpafailure,
   memory_hpafailure, node_not_ready, node_conditions,
   lb_latency, lb_request_rate, lb_5xx_errors, lb_4xx_errors,
   lb_healthy_hosts, lb_unhealthy_hosts, lb_surge_queue, lb_spillover_count,
   nlb_active_flow_count, nlb_new_flow_count,
   rds_cpu, rds_memory, rds_connections, rds_diskusage, rds_aurora_diskusage,
   rds_WriteIOPS, rds_ReadIOPS, rds_TransactionLogsDiskUsage,
   rds_ReplicationSlotDiskUsage, rds_OldestReplicationSlotLag, rds_ReplicaLag,
   rds_read_latency, rds_write_latency, rds_dbload_cpu, rds_swap_usage,
   sqs_queue_age, sqs_queue_size,
   error_5xx, error_4xx, execution_error, count_metric, latency_metric,
   lambda_invocations, lambda_throttles, lambda_errors, lambda_duration,
   endpoint_configs, grpc_configs,
   redis_memory_usage, redis_cache_hit_rate, redis_cpu_utilization,
   redis_curr_connections, redis_database_memory_usage_percentage,
   redis_latency, redis_network_bytesin, redis_network_bytesout,
   ssl_cert_expiry, ses_bounce_rate, ses_complaint_rate, ses_send_quota,
   karpenter_scheduler_queue_depth, karpenter_pods_startup_duration_p95,
   karpenter_disruption_failures, karpenter_nodepool_exhaustion,
   karpenter_cloudprovider_errors, karpenter_interruption_spikes,
   karpenter_leader_election, karpenter_reconciliation_latency_p99.

4. Special: `custom_alerts` — richer shape:

     map(object({
       expr_template     = string
       alert_description = string
       warning           = optional(object({ threshold=number, duration=string, operator=string }))
       critical          = optional(object({ threshold=number, duration=string, operator=string }))
       interval_seconds  = optional(string, "60")
       pending_period    = optional(string, "0s")
       keep_firing_for   = optional(string, "0")
       mute_timings      = optional(list(string), [])
       reducer           = optional(string, "last")
       lookback_seconds  = optional(number, 600)
       extra_labels      = optional(map(string), {})
     }))
     default = {}

### main.tf

Declare ONE `module` block per slug from the master prompt's table.
Each block:
- source = "./modules/<folder>"
- depends_on = [module.notifications]  (except the notifications and
  message_template blocks themselves)
- passes team_name, product, environments, random_suffix, datasource_uid,
  contact_point_name, plus the alert map(s) it owns
- providers = { grafana = grafana }
- count = contains(var.enabled_modules, "<slug>") ? 1 : 0

The module folders don't exist yet — that's fine, we're wiring. Later
tasks will create them. Use the Module→Folder table from the master
prompt.

Do not run terraform init yet — modules are empty.
Only run `terraform fmt -recursive` at the end.
```

**Expected output:** `providers.tf`, `data.tf`, `variables.tf` populated; `main.tf` has 16 `module` blocks, each `count`-gated.

**Test:** `terraform fmt -check -recursive` clean. (`terraform validate` will fail — modules don't exist yet. That's expected.)

---

### Task 3 — Notifications module

**Goal:** build the contact-points + mute-timings module. This must come before any typed alert module because every rule depends on the contact point name.

**Prerequisites:** Task 2 done.

**Prompt to paste:**

```
Task 3 — modules/notifications.

Create modules/notifications/ with three files:

### providers.tf
Standard: terraform >= 1.10.4, require grafana/grafana = 4.0.1.

### variables.tf
Declare `contact_point_name` (string), `contact_points` (same shape as
root), `teams_mute_config` (same shape as root, default {}).

### contact_points.tf

resource "grafana_contact_point" "combined_contact_point" {
  name = var.contact_point_name

  dynamic "slack" {
    for_each = { for k,v in var.contact_points : k => v if v.type == "slack" }
    content {
      url   = slack.value.url
      title = "${slack.key}: {{ template \"Email.Subject\" . }}"
    }
  }
  dynamic "email" {
    for_each = { for k,v in var.contact_points : k => v if v.type == "email" }
    content {
      addresses = email.value.addresses
      subject   = "{{ template \"Email.Subject\" . }}"
    }
  }
  dynamic "webhook" {
    for_each = { for k,v in var.contact_points : k => v if v.type == "webhook" }
    content {
      url   = webhook.value.url
      title = "{{ template \"Email.Subject\" . }}"
    }
  }
}

resource "grafana_mute_timing" "team_mute_timing" {
  for_each = var.teams_mute_config
  name     = each.value.name
  intervals {
    dynamic "times" {
      for_each = each.value.times
      content { start = times.value.start; end = times.value.end }
    }
    weekdays = each.value.weekdays
    location = each.value.location
  }
}

Run `terraform fmt -recursive` at the end.
```

**Expected output:** `modules/notifications/{providers.tf, variables.tf, contact_points.tf}`.

**Test:** `terraform fmt -check -recursive` clean; `terraform -chdir=modules/notifications validate` clean after a one-off `terraform init -backend=false` inside that directory (or inside root once more modules land).

---

### Task 4 — Pattern-setter module (`modules/kafka`)

**Goal:** build ONE typed alert module end-to-end. This becomes the template every other typed module copies. The exact three-`data`-block structure, the dynamic rule generation, and the `notification_settings` block must be nailed here.

**Prerequisites:** Tasks 2 and 3 done.

**Prompt to paste:**

```
Task 4 — modules/kafka (the pattern every typed module will follow).

Create modules/kafka/ with providers.tf, variables.tf, alerts.tf.

### variables.tf
Declare `team_name`, `product`, `environments`, `random_suffix`,
`datasource_uid`, `contact_point_name`, and the nine kafka maps from the
root (kafka_lag, kafka_partition_offline, kafka_cpu, kafka_applogs_disk,
kafka_datalogs_disk, kafka_root_disk, kafka_memory_usage,
kafka_partition_count, kafka_under_replicated) with the same shapes as
root.

### alerts.tf

Create ONE folder resource first:

resource "grafana_folder" "rule_folder" {
  title = "${var.team_name}-${var.product}-${var.environments}-${var.random_suffix}-kafka-alerts"
}

Then ONE `grafana_rule_group` per kafka map, following EXACTLY this
pattern (shown for `kafka_lag`; repeat the pattern for the other eight,
swapping expr_template, name_suffix, description text):

resource "grafana_rule_group" "kafka_lag_alerts" {
  for_each         = length(keys(var.kafka_lag)) > 0 ? toset([var.environments]) : toset([])
  org_id           = 1
  name             = "${each.key}_kafka_lag_alerts"
  folder_uid       = grafana_folder.rule_folder.uid
  interval_seconds = values(var.kafka_lag)[0].interval_seconds

  dynamic "rule" {
    for_each = flatten([
      [for kafka_name, kafka_config in var.kafka_lag : [
        {
          kafka_name      = kafka_name
          name_suffix     = "kafka_consumer_lag"
          severity        = "warning"
          threshold       = kafka_config.warning.threshold
          duration        = kafka_config.warning.duration
          expr_template   = "avg by (consumer_group, cluster_name, topic) (avg_over_time(aws_kafka_max_offset_lag{{{labels}}}[{{duration}}]))"
          description     = "Consumer lag is above {{threshold}} messages for {{pending_period}}"
          operator        = "gt"
          env             = each.key
          labels          = kafka_config.labels
          pending_period  = kafka_config.pending_period
          keep_firing_for = kafka_config.keep_firing_for
          mute_timings    = kafka_config.mute_timings
        },
        {
          kafka_name      = kafka_name
          name_suffix     = "kafka_consumer_lag"
          severity        = "critical"
          threshold       = kafka_config.critical.threshold
          duration        = kafka_config.critical.duration
          expr_template   = "avg by (consumer_group, cluster_name, topic) (avg_over_time(aws_kafka_max_offset_lag{{{labels}}}[{{duration}}]))"
          description     = "Consumer lag is above {{threshold}} messages for {{pending_period}}"
          operator        = "gt"
          env             = each.key
          labels          = kafka_config.labels
          pending_period  = kafka_config.pending_period
          keep_firing_for = kafka_config.keep_firing_for
          mute_timings    = kafka_config.mute_timings
        }
      ]]
    ])

    content {
      for             = rule.value.pending_period
      keep_firing_for = rule.value.keep_firing_for
      name            = "${rule.value.env}_${rule.value.name_suffix}_${rule.value.severity}_for_${rule.value.kafka_name}_${rule.key}"
      condition       = "C"
      no_data_state   = "OK"
      exec_err_state  = "KeepLast"

      annotations = {
        summary = replace("${rule.value.name_suffix} ({{severity}})", "{{severity}}", rule.value.severity)
        description = replace(
          replace(rule.value.description, "{{threshold}}", rule.value.threshold),
          "{{pending_period}}", rule.value.pending_period
        )
        threshold      = rule.value.threshold
        pending_period = rule.value.pending_period
      }
      labels = {
        combined_label = "${var.team_name}-${var.product}-${each.key}-${var.random_suffix}"
      }

      # A — PromQL
      data {
        ref_id = "A"
        relative_time_range { from = 600, to = 0 }
        datasource_uid = var.datasource_uid
        model = jsonencode({
          editorMode = "builder"
          exemplar   = false
          expr = replace(
            replace(
              rule.value.expr_template,
              "{{labels}}",
              length(keys(rule.value.labels)) > 0 ? join(",", [for k,v in rule.value.labels : "${k}${v.operator}\"${v.value}\""]) : ""
            ),
            "{{duration}}",
            rule.value.duration
          )
          format        = "table"
          instant       = false
          intervalMs    = 1000
          legendFormat  = "__auto"
          maxDataPoints = 43200
          range         = true
          refId         = "A"
        })
      }

      # B — reduce
      data {
        ref_id = "B"
        relative_time_range { from = 0, to = 0 }
        datasource_uid = "__expr__"
        model = jsonencode({
          conditions = [{
            evaluator = { params = [0,0], type = "gt" }
            operator  = { type = "and" }
            query     = { params = [] }
            reducer   = { params = [], type = "avg" }
            type      = "query"
          }]
          datasource    = { name = "Expression", type = "__expr__", uid = "__expr__" }
          expression    = "A"
          intervalMs    = 1000
          maxDataPoints = 43200
          reducer       = "last"
          refId         = "B"
          type          = "reduce"
        })
      }

      # C — threshold
      data {
        ref_id = "C"
        relative_time_range { from = 0, to = 0 }
        datasource_uid = "__expr__"
        model = jsonencode({
          conditions = [{
            evaluator = { params = [rule.value.threshold], type = rule.value.operator }
            operator  = { type = "and" }
            query     = { params = ["C"] }
            reducer   = { params = [], type = "last" }
            type      = "query"
          }]
          datasource    = { type = "__expr__", uid = "__expr__" }
          expression    = "B"
          intervalMs    = 1000
          maxDataPoints = 43200
          operator      = rule.value.operator
          refId         = "C"
          threshold     = rule.value.threshold
          type          = "threshold"
        })
      }

      is_paused = false
      notification_settings {
        contact_point = var.contact_point_name
        group_by = [
          "alertname","grafana_folder","dbinstanceidentifier","dbname",
          "queue_name","elb_name","kafka_topic","topic","consumer_group",
          "cluster_name","kube_cluster_name","kube_namespace","pod_name",
          "service","environment","functionname","apiname","url"
        ]
        group_wait      = "30s"
        group_interval  = "5m"
        repeat_interval = "4h"
        mute_timings    = rule.value.mute_timings
      }
    }
  }
}

Now repeat this `grafana_rule_group` resource for the OTHER eight kafka
maps, using these PromQL templates VERBATIM:

| Map name                | name_suffix                        | expr_template |
|-------------------------|------------------------------------|---------------|
| kafka_partition_offline | kafka_offline_partitions           | avg by ( cluster_name)(avg_over_time(aws_kafka_offline_partitions_count{{{labels}}}[{{duration}}])) |
| kafka_cpu               | kafka_cpu_usage                    | avg by (cluster_name,broker_id) (avg_over_time(aws_kafka_cpu_system{{{labels}}}[{{duration}}])) |
| kafka_datalogs_disk     | kafka_datalog_disk_usage           | avg by(broker_id, cluster_name) (avg_over_time(aws_kafka_kafka_data_logs_disk_used{{{labels}}}[{{duration}}])) |
| kafka_applogs_disk      | kafka_applogs_disk_usage           | avg by(broker_id, cluster_name) (avg_over_time(aws_kafka_kafka_app_logs_disk_used{{{labels}}}[{{duration}}])) |
| kafka_root_disk         | kafka_root_disk_usage              | avg by(broker_id, cluster_name) (avg_over_time(aws_kafka_root_disk_used{{{labels}}}[{{duration}}])) |
| kafka_partition_count   | kafka_partition_count              | avg by (cluster_name) (avg_over_time(aws_kafka_global_partition_count{{{labels}}}[{{duration}}])) |
| kafka_memory_usage      | kafka_memory_usage                 | avg by (broker_id, cluster_name) (avg_over_time(aws_kafka_memory_used{{{labels}}}[{{duration}}])) |
| kafka_under_replicated  | kafka_under_replicated_partitions  | sum by (cluster_name) (avg_over_time(aws_kafka_under_replicated_partitions{{{labels}}}[{{duration}}])) |

All use operator = "gt".

Run `terraform fmt -recursive` at the end and report the file paths.
```

**Expected output:** `modules/kafka/{providers.tf, variables.tf, alerts.tf}` with nine `grafana_rule_group` resources plus the folder.

**Test:** From repo root, `terraform init -backend=false && terraform validate` — must be clean.

---

### Task 5 — Remaining typed modules (one shot)

**Goal:** build the other eleven typed modules by copying the kafka pattern, swapping only the folder title, the map names, the `name_suffix`es, and the PromQL templates.

**Prerequisites:** Task 4 done — Claude has the pattern in context.

**Prompt to paste:**

```
Task 5 — Remaining typed modules.

Copy the kafka pattern (folder + for_each rule group + dynamic rule with
warning/critical + the A/B/C data blocks + notification_settings) to the
following modules. For each module, create providers.tf, variables.tf,
and either alerts.tf or main.tf (match the convention of existing modules
— alerts.tf for kafka/rds/sqs/loadbalancer/kubernetes/ses, main.tf for
the rest).

For each module below, create one `grafana_folder` whose title is
"${team_name}-${product}-${environments}-${random_suffix}-<module-tag>-alerts".
The <module-tag> is the module folder name minus any underscores
(kafka, rds, sqs, loadbalancer, kubernetes, ses, apigateway, lambda,
endpoint, grpc, redis, ssl, karpenter).

Then, one `grafana_rule_group` per map, using these PromQL templates
VERBATIM. Unless marked otherwise, operator = "gt".

### modules/rds (alerts.tf)
| Map                            | name_suffix                     | expr_template |
|--------------------------------|---------------------------------|---------------|
| rds_cpu                        | rds_high_cpu_usage              | avg by (dbinstanceidentifier)(avg_over_time(aws_rds_cpuutilization{{{labels}}}[{{duration}}])) |
| rds_memory                     | rds_low_freeable_memory         | avg by (dbinstanceidentifier)(avg_over_time(aws_rds_freeable_memory{{{labels}}}[{{duration}}]))   ← operator = "lt" |
| rds_connections                | rds_high_connections            | avg by (dbinstanceidentifier)(avg_over_time(aws_rds_database_connections{{{labels}}}[{{duration}}])) |
| rds_diskusage                  | rds_high_disk_usage             | 100 - (avg_over_time(aws_rds_free_storage_space{{{labels}}}[{{duration}}]) / avg_over_time(aws_rds_allocated_storage{{{labels}}}[{{duration}}]) * 100) |
| rds_aurora_diskusage           | rds_aurora_disk_usage           | avg by (dbinstanceidentifier)(avg_over_time(aws_rds_volume_bytes_used{{{labels}}}[{{duration}}])) |
| rds_WriteIOPS                  | rds_write_iops                  | avg by (dbinstanceidentifier)(avg_over_time(aws_rds_write_iops{{{labels}}}[{{duration}}])) |
| rds_ReadIOPS                   | rds_read_iops                   | avg by (dbinstanceidentifier)(avg_over_time(aws_rds_read_iops{{{labels}}}[{{duration}}])) |
| rds_read_latency               | rds_read_latency                | avg by (dbinstanceidentifier)(avg_over_time(aws_rds_read_latency{{{labels}}}[{{duration}}])) |
| rds_write_latency              | rds_write_latency               | avg by (dbinstanceidentifier)(avg_over_time(aws_rds_write_latency{{{labels}}}[{{duration}}])) |
| rds_ReplicaLag                 | rds_replica_lag                 | avg by (dbinstanceidentifier)(avg_over_time(aws_rds_replica_lag{{{labels}}}[{{duration}}])) |
| rds_OldestReplicationSlotLag   | rds_oldest_replication_slot_lag | avg by (dbinstanceidentifier)(avg_over_time(aws_rds_oldest_replication_slot_lag{{{labels}}}[{{duration}}])) |
| rds_ReplicationSlotDiskUsage   | rds_replication_slot_disk_usage | avg by (dbinstanceidentifier)(avg_over_time(aws_rds_replication_slot_disk_usage{{{labels}}}[{{duration}}])) |
| rds_TransactionLogsDiskUsage   | rds_transaction_logs_disk_usage | avg by (dbinstanceidentifier)(avg_over_time(aws_rds_transaction_logs_disk_usage{{{labels}}}[{{duration}}])) |
| rds_dbload_cpu                 | rds_dbload_cpu                  | avg by (dbinstanceidentifier)(avg_over_time(aws_rds_dbload_cpu{{{labels}}}[{{duration}}])) |
| rds_swap_usage                 | rds_swap_usage                  | avg by (dbinstanceidentifier)(avg_over_time(aws_rds_swap_usage{{{labels}}}[{{duration}}])) |

### modules/sqs (alerts.tf)
| sqs_queue_size | sqs_queue_size  | avg by (queue_name)(avg_over_time(aws_sqs_approximate_number_of_messages_visible{{{labels}}}[{{duration}}])) |
| sqs_queue_age  | sqs_queue_age   | avg by (queue_name)(avg_over_time(aws_sqs_approximate_age_of_oldest_message{{{labels}}}[{{duration}}])) |

### modules/loadbalancer (alerts.tf)
| lb_latency          | lb_latency              | avg by (elb_name)(avg_over_time(aws_applicationelb_target_response_time_average{{{labels}}}[{{duration}}])) |
| lb_request_rate     | lb_request_rate         | sum by (elb_name)(rate(aws_applicationelb_request_count_sum{{{labels}}}[{{duration}}])) |
| lb_5xx_errors       | lb_5xx_errors           | sum by (elb_name)(rate(aws_applicationelb_httpcode_elb_5xx_count_sum{{{labels}}}[{{duration}}])) |
| lb_4xx_errors       | lb_4xx_errors           | sum by (elb_name)(rate(aws_applicationelb_httpcode_elb_4xx_count_sum{{{labels}}}[{{duration}}])) |
| lb_healthy_hosts    | lb_healthy_hosts        | avg by (elb_name)(avg_over_time(aws_applicationelb_healthy_host_count_minimum{{{labels}}}[{{duration}}]))   ← operator = "lt" |
| lb_unhealthy_hosts  | lb_unhealthy_hosts      | avg by (elb_name)(avg_over_time(aws_applicationelb_un_healthy_host_count_maximum{{{labels}}}[{{duration}}])) |
| lb_surge_queue      | lb_surge_queue          | avg by (elb_name)(avg_over_time(aws_applicationelb_surge_queue_length_maximum{{{labels}}}[{{duration}}])) |
| lb_spillover_count  | lb_spillover_count      | sum by (elb_name)(aws_applicationelb_spillover_count_sum{{{labels}}}) |
| nlb_active_flow_count | nlb_active_flow_count | avg by (elb_name)(avg_over_time(aws_networkelb_active_flow_count{{{labels}}}[{{duration}}])) |
| nlb_new_flow_count    | nlb_new_flow_count    | sum by (elb_name)(rate(aws_networkelb_new_flow_count{{{labels}}}[{{duration}}])) |

### modules/kubernetes (alerts.tf)
Use `kube_*` / `container_*` metrics from kube-state-metrics / cAdvisor.
Example mappings:
| k8s_pod_cpu     | k8s_pod_high_cpu    | avg by (pod_name, kube_namespace, kube_cluster_name)(avg_over_time(container_cpu_usage{{{labels}}}[{{duration}}])) |
| k8s_pod_memory  | k8s_pod_high_memory | avg by (pod_name, kube_namespace, kube_cluster_name)(avg_over_time(container_memory_usage{{{labels}}}[{{duration}}])) |
| k8s_pod_restarts | k8s_pod_restarts   | sum by (pod_name, kube_namespace, kube_cluster_name)(increase(kube_pod_container_status_restarts_total{{{labels}}}[{{duration}}])) |
| crashloopbackoff | k8s_crashloopbackoff | sum by (pod_name, kube_namespace, kube_cluster_name)(kube_pod_container_status_waiting_reason{reason="CrashLoopBackOff",{{labels}}}) |
| failed_state    | k8s_pod_failed      | sum by (pod_name, kube_namespace, kube_cluster_name)(kube_pod_status_phase{phase="Failed",{{labels}}}) |
| imagepullbackoff | k8s_imagepullbackoff | sum by (pod_name, kube_namespace, kube_cluster_name)(kube_pod_container_status_waiting_reason{reason="ImagePullBackOff",{{labels}}}) |
| PV_Usage        | k8s_pv_usage        | 100 * sum by (persistentvolumeclaim, kube_namespace)(kubelet_volume_stats_used_bytes{{{labels}}}) / sum by (persistentvolumeclaim, kube_namespace)(kubelet_volume_stats_capacity_bytes{{{labels}}}) |
| generic_pv_usage | generic_pv_usage    | same as PV_Usage |
| k8s_node_cpu    | k8s_node_cpu        | avg by (node)(avg_over_time(node_cpu_usage{{{labels}}}[{{duration}}])) |
| k8s_node_memory | k8s_node_memory     | avg by (node)(avg_over_time(node_memory_usage{{{labels}}}[{{duration}}])) |
| k8s_node_disk_usage | k8s_node_disk   | avg by (node)(avg_over_time(node_disk_usage{{{labels}}}[{{duration}}])) |
| oomkilled_containers | k8s_oomkilled  | sum by (pod_name, kube_namespace, kube_cluster_name)(kube_pod_container_status_terminated_reason{reason="OOMKilled",{{labels}}}) |
| node_not_ready  | k8s_node_not_ready  | sum by (node)(kube_node_status_condition{condition="Ready",status="false",{{labels}}}) |

For every remaining kubernetes map (deployments_lesser_replicas,
statefulsets_lesser_replicas, daemonsets_lesser_replicas, agent_collector,
Pinot_controller, Pinot_realtime_consumption, Realtime_server_PV_Usage,
pinot_segments, k8s_container_cpu, k8s_container_memory, pod_failed,
terminated_errors, evicted_containers, pdb_healthy, cpu_hpafailure,
memory_hpafailure, node_conditions), use the same pattern with the
corresponding `kube_*` metric. If a metric name is not obvious, STOP and
ask me before guessing — I will tell you what our exporters emit.

### modules/apigateway (main.tf)
| error_4xx       | api_4xx_errors     | sum by (apiname)(rate(aws_apigateway_4xx_error{{{labels}}}[{{duration}}])) |
| error_5xx       | api_5xx_errors     | sum by (apiname)(rate(aws_apigateway_5xx_error{{{labels}}}[{{duration}}])) |
| execution_error | api_execution_error| sum by (apiname)(rate(aws_apigateway_execution_error{{{labels}}}[{{duration}}])) |
| count_metric    | api_count          | sum by (apiname)(rate(aws_apigateway_count{{{labels}}}[{{duration}}])) |
| latency_metric  | api_latency        | avg by (apiname)(avg_over_time(aws_apigateway_latency{{{labels}}}[{{duration}}])) |

### modules/lambda (main.tf)
| lambda_invocations | lambda_invocations | sum by (functionname)(rate(aws_lambda_invocations{{{labels}}}[{{duration}}])) |
| lambda_throttles   | lambda_throttles   | sum by (functionname)(rate(aws_lambda_throttles{{{labels}}}[{{duration}}])) |
| lambda_errors      | lambda_errors      | sum by (functionname)(rate(aws_lambda_errors{{{labels}}}[{{duration}}])) |
| lambda_duration    | lambda_duration    | avg by (functionname)(avg_over_time(aws_lambda_duration{{{labels}}}[{{duration}}])) |

### modules/endpoint_monitoring (main.tf) — CRITICAL ONLY, one rule per entry
Variable is `endpoint_configs` with this shape (critical only, no warning):
  map(object({
    critical = object({ threshold=number, duration=string })
    labels   = map(object({ value=string, operator=string }))
    interval_seconds=optional(string,"60"),
    pending_period=optional(string,"0s"),
    keep_firing_for=optional(string,"0"),
    mute_timings=optional(list(string),[])
  }))

The flatten emits ONE entry per endpoint (not warning+critical):
  name_suffix   = "endpoint_down"
  severity      = "critical"
  threshold     = endpoint_config.critical.threshold
  duration      = endpoint_config.critical.duration
  expr_template = "min_over_time(network_http_can_connect{{{labels}}}[{{duration}}])"
  operator      = "eq"
  description   = "Endpoint is down for {{pending_period}}"

### modules/grpc_endpoint_monitoring (main.tf)
Same shape as endpoint_monitoring, variable is `grpc_configs`.
expr_template = "min_over_time(grpc_health_status{{{labels}}}[{{duration}}])"
name_suffix   = "grpc_endpoint_down"

### modules/redis (main.tf)
| redis_memory_usage                     | redis_memory_usage        | avg by (cache_cluster_id)(avg_over_time(aws_elasticache_database_memory_usage_percentage{{{labels}}}[{{duration}}])) |
| redis_cache_hit_rate                   | redis_cache_hit_rate      | avg by (cache_cluster_id)(avg_over_time(aws_elasticache_cache_hit_rate{{{labels}}}[{{duration}}]))   ← operator = "lt" |
| redis_cpu_utilization                  | redis_cpu                 | avg by (cache_cluster_id)(avg_over_time(aws_elasticache_engine_cpu_utilization{{{labels}}}[{{duration}}])) |
| redis_curr_connections                 | redis_curr_connections    | avg by (cache_cluster_id)(avg_over_time(aws_elasticache_curr_connections{{{labels}}}[{{duration}}])) |
| redis_database_memory_usage_percentage | redis_db_memory_pct       | avg by (cache_cluster_id)(avg_over_time(aws_elasticache_database_memory_usage_percentage{{{labels}}}[{{duration}}])) |
| redis_latency                          | redis_latency             | avg by (cache_cluster_id)(avg_over_time(aws_elasticache_string_based_cmds_latency{{{labels}}}[{{duration}}])) |
| redis_network_bytesin                  | redis_network_bytesin     | sum by (cache_cluster_id)(rate(aws_elasticache_network_bytes_in{{{labels}}}[{{duration}}])) |
| redis_network_bytesout                 | redis_network_bytesout    | sum by (cache_cluster_id)(rate(aws_elasticache_network_bytes_out{{{labels}}}[{{duration}}])) |

### modules/ses (alerts.tf)
| ses_bounce_rate    | ses_bounce_rate    | avg(aws_ses_reputation_bounce_rate{{{labels}}}) |
| ses_complaint_rate | ses_complaint_rate | avg(aws_ses_reputation_complaint_rate{{{labels}}}) |
| ses_send_quota     | ses_send_quota     | avg(aws_ses_sending_quota_usage{{{labels}}}) |

### modules/ssl (main.tf)
| ssl_cert_expiry | ssl_cert_expiry | (ssl_cert_not_after{{{labels}}} - time()) / 86400   ← operator = "lt" (threshold = days) |

### modules/karpenter (main.tf)
| karpenter_scheduler_queue_depth      | karpenter_scheduler_queue_depth     | max(karpenter_scheduler_queue_depth{{{labels}}}) |
| karpenter_pods_startup_duration_p95  | karpenter_pods_startup_p95          | histogram_quantile(0.95, sum by (le)(rate(karpenter_pods_startup_duration_seconds_bucket{{{labels}}}[{{duration}}]))) |
| karpenter_disruption_failures        | karpenter_disruption_failures       | sum(increase(karpenter_disruption_failures_total{{{labels}}}[{{duration}}])) |
| karpenter_nodepool_exhaustion        | karpenter_nodepool_exhaustion       | sum(karpenter_nodepool_exhaustion{{{labels}}}) |
| karpenter_cloudprovider_errors       | karpenter_cloudprovider_errors      | sum(increase(karpenter_cloudprovider_errors_total{{{labels}}}[{{duration}}])) |
| karpenter_interruption_spikes        | karpenter_interruption_spikes       | sum(increase(karpenter_interruption_events_total{{{labels}}}[{{duration}}])) |
| karpenter_leader_election            | karpenter_leader_election           | max(karpenter_leader_election{{{labels}}})   ← operator = "lt" |
| karpenter_reconciliation_latency_p99 | karpenter_reconciliation_latency_p99 | histogram_quantile(0.99, sum by (le)(rate(karpenter_controller_runtime_reconcile_time_seconds_bucket{{{labels}}}[{{duration}}]))) |

Keep the exact same three-data-block structure, annotations, labels,
notification_settings, and rule name format as modules/kafka.

If any metric name above feels wrong for your Prometheus setup, STOP and
ask me before writing — I'll confirm. Do not substitute "better" names.

Run `terraform fmt -recursive` and `terraform init -backend=false &&
terraform validate` from the repo root at the end. Report any errors.
```

**Expected output:** eleven new module folders under `modules/`.

**Test:** `terraform fmt -check -recursive` clean; `terraform init -backend=false && terraform validate` clean.

---

### Task 6 — `custom_queries` module (escape hatch)

**Goal:** build the generic module that accepts arbitrary PromQL and does not substitute `{{labels}}` / `{{duration}}`.

**Prerequisites:** Task 4 done (same pattern, with differences noted below).

**Prompt to paste:**

```
Task 6 — modules/custom_queries.

Create modules/custom_queries/ with providers.tf, variables.tf, main.tf.

### variables.tf
Declare team_name, product, environments, random_suffix, datasource_uid,
contact_point_name, and `custom_alerts` with the richer shape from
the root variables.tf (expr_template, alert_description, optional
warning/critical, interval_seconds, pending_period, keep_firing_for,
mute_timings, reducer, lookback_seconds, extra_labels).

### main.tf

resource "grafana_folder" "rule_folder" {
  title = "${var.team_name}-${var.product}-${var.environments}-${var.random_suffix}-CustomMetrics"
}

resource "grafana_rule_group" "custom_alerts_group" {
  for_each           = length(keys(var.custom_alerts)) > 0 ? var.custom_alerts : {}
  org_id             = 1
  name               = "${each.key}-${var.environments}-alerts"
  folder_uid         = grafana_folder.rule_folder.uid
  interval_seconds   = each.value.interval_seconds
  disable_provenance = true

  dynamic "rule" {
    for_each = {
      for s_key, s_value in {
        warning  = each.value.warning
        critical = each.value.critical
      } : "${each.key}-${s_key}" => {
        alert_name       = each.key
        severity         = s_key
        threshold        = s_value.threshold
        duration         = s_value.duration
        expr_template    = each.value.expr_template
        description      = each.value.alert_description
        operator         = s_value.operator
        env              = var.environments
        pending_period   = each.value.pending_period
        keep_firing_for  = each.value.keep_firing_for
        mute_timings     = each.value.mute_timings
        reducer          = each.value.reducer
        lookback_seconds = each.value.lookback_seconds
        extra_labels     = each.value.extra_labels
      } if s_value != null
    }

    content {
      name           = "${rule.value.env}_${rule.value.alert_name}_${rule.value.severity}"
      condition      = "C"
      no_data_state  = "OK"
      exec_err_state = "KeepLast"

      annotations = {
        summary     = "${rule.value.alert_name} ${rule.value.severity} (${rule.value.duration} duration)"
        description = replace(
          replace(rule.value.description, "{{threshold}}", rule.value.threshold),
          "{{pending_period}}", rule.value.pending_period
        )
        threshold      = tostring(rule.value.threshold)
        pending_period = rule.value.pending_period
      }

      labels = merge({
        combined_label = "${var.team_name}-${var.product}-${var.environments}-${var.random_suffix}"
        severity       = rule.value.severity
        alert_name     = rule.value.alert_name
        environment    = rule.value.env
      }, rule.value.extra_labels)

      # A — PromQL as-is (NO {{labels}} / {{duration}} substitution)
      data {
        ref_id = "A"
        relative_time_range { from = rule.value.lookback_seconds, to = 0 }
        datasource_uid = var.datasource_uid
        model = jsonencode({
          editorMode    = "builder"
          exemplar      = false
          expr          = rule.value.expr_template
          format        = "table"
          instant       = false
          intervalMs    = 1000
          legendFormat  = "__auto"
          maxDataPoints = 43200
          range         = true
          refId         = "A"
        })
      }

      # B — reduce (reducer comes from rule.value.reducer, default "last")
      data {
        ref_id = "B"
        relative_time_range { from = 0, to = 0 }
        datasource_uid = "__expr__"
        model = jsonencode({
          conditions = [{
            evaluator = { params = [0,0], type = "gt" }
            operator  = { type = "and" }
            query     = { params = [] }
            reducer   = { params = [], type = rule.value.reducer }
            type      = "query"
          }]
          datasource    = { name = "Expression", type = "__expr__", uid = "__expr__" }
          expression    = "A"
          intervalMs    = 1000
          maxDataPoints = 43200
          reducer       = rule.value.reducer
          refId         = "B"
          type          = "reduce"
        })
      }

      # C — threshold
      data {
        ref_id = "C"
        relative_time_range { from = 0, to = 0 }
        datasource_uid = "__expr__"
        model = jsonencode({
          conditions = [{
            evaluator = { params = [rule.value.threshold], type = rule.value.operator }
            operator  = { type = "and" }
            query     = { params = [] }
            reducer   = { params = [], type = "last" }
            type      = "query"
          }]
          datasource = { type = "__expr__", uid = "__expr__" }
          expression = "B"
          intervalMs = 1000
          operator   = rule.value.operator
          refId      = "C"
          threshold  = rule.value.threshold
          type       = "threshold"
        })
      }

      for             = rule.value.pending_period
      keep_firing_for = rule.value.keep_firing_for
      is_paused       = false

      notification_settings {
        contact_point = var.contact_point_name
        group_by = [
          "alertname","grafana_folder","dbinstanceidentifier","dbname",
          "queue_name","elb_name","kafka_topic","topic","consumer_group",
          "kube_cluster_name","kube_namespace","pod_name","service",
          "environment","functionname","apiname","url",
          "lender_api_name","agreement_id","client_name","state_name",
          "task_name","namespace","task_queue","temporal_namespace",
          "temporal_task_queue","task_type","partnership_id",
          "temporal_workflow_type","worker_type"
        ]
        group_wait      = "15s"
        group_interval  = "1m"
        repeat_interval = "4h"
        mute_timings    = rule.value.mute_timings
      }
    }
  }
}

Note the differences from kafka:
- lookback_seconds is dynamic (not hardcoded 600).
- reducer is dynamic.
- expr_template is used AS-IS (no replace()).
- group_by is extended with temporal + custom labels.
- group_wait = "15s", group_interval = "1m".

Run `terraform fmt` and `terraform validate` at the end.
```

**Expected output:** `modules/custom_queries/{providers.tf, variables.tf, main.tf}`.

**Test:** `terraform init -backend=false && terraform validate` clean.

---

### Task 7 — `message_template` module

**Goal:** build the shared subject-template module.

**Prerequisites:** Task 2 done.

**Prompt to paste:**

```
Task 7 — modules/message_template.

Create modules/message_template/ with versions.tf, variables.tf, main.tf.

### versions.tf
terraform >= 1.10.4, require grafana/grafana = 4.0.1.

### variables.tf
variable "message_templates" {
  description = "Map of Grafana message templates. Key = template name."
  type = map(object({ content = string }))
  default = {}
}

### main.tf
resource "grafana_message_template" "templates" {
  for_each           = var.message_templates
  name               = each.key
  template           = each.value.content
  disable_provenance = true
  lifecycle {
    prevent_destroy = true
    ignore_changes  = all
  }
}

Also add this `removed` block to the ROOT main.tf (after the module
blocks) so that a legacy template resource can be dropped from state
without destroying it in Grafana:

removed {
  from = module.notifications.grafana_message_template.all_alerts_subject
  lifecycle { destroy = false }
}

Run `terraform fmt` and `terraform validate`.
```

**Expected output:** `modules/message_template/{versions.tf, variables.tf, main.tf}` + the `removed {}` block added to root `main.tf`.

**Test:** `terraform init -backend=false && terraform validate` clean.

---

### Task 8 — First product workspace + docs

**Goal:** create one real tfvars workspace under `products/` that exercises `notifications` + `custom_queries`, plus write the two README files.

**Prerequisites:** Tasks 1–7 done.

**Prompt to paste:**

```
Task 8 — First product workspace and docs.

### products/<env>/<region>/<env-tier>/<product>/backend.tfvars

bucket         = "<tf-state-bucket>"
key            = "<env>/<region>/<product>/alerts/terraform.tfstate"
region         = "<aws-region>"
encrypt        = true
dynamodb_table = "<tf-state-lock-table>"

### products/<env>/<region>/<env-tier>/<product>/terraform.tfvars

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
    warning  = { threshold = 10,  duration = "5m", operator = "gt" }
    critical = { threshold = 100, duration = "5m", operator = "gt" }
  }
}

### README.md (root)

Fill in the H2 sections created in Task 1:
- Purpose: one paragraph.
- Repo layout: the tree from the master prompt.
- Modules: a table of the 16 slugs with one-line descriptions.
- Workspaces: how to run init / plan / apply per workspace.
- How to add a new alert: either add a key to an existing typed module's
  tfvars map, or add an entry to `custom_alerts`.
- How to onboard a new product: point to the Part 3 onboarding prompt
  and to `products/readme.md`.

### products/readme.md

Author guide for tfvars:
- How to find PromQL labels in Grafana Explore (run the metric with
  empty `{}` and inspect the Table view for available key=value pairs).
- The tfvars shape per typed module.
- The contact-point naming rule.
- How to pick `grafana_url` and `grafana_secret_name` per Grafana
  instance (table of placeholders).

Run `terraform fmt -recursive` at the end.
From the workspace folder, do NOT run init/apply yet — report the two
tfvars paths back to me and I will run them.
```

**Expected output:** one workspace under `products/` and two README files filled in.

**Test:** `terraform fmt -check -recursive` clean. From the workspace dir, you (the human) run `terraform init -backend-config=backend.tfvars && terraform validate && terraform plan -var-file=terraform.tfvars` against a sandbox Grafana to confirm end-to-end.

---

## PART 3 — Onboarding prompt (reuse for every new workspace)

Paste this whenever a team asks for alerts for a new product. Fill in the bracketed values with facts you collect from the team.

```
Onboard a new product workspace in the Grafana alerts Terraform repo.

### Identity
team_name       = "<team>"
product         = "<product>"
environments    = "<env>"           # e.g. dev, qa, stg, prd
random_suffix   = "<region-or-cluster-tag>"
aws_region      = "<aws-region>"

### Grafana instance
grafana_url         = "https://<grafana-host-for-this-org-and-env>"
grafana_secret_name = "<aws-secretsmanager-secret-name-with-{\"api_key\":\"…\"}>"
datasource_uid      = "<grafana-datasource-uid-for-the-prometheus-compatible-source>"

### State
Use S3 key "<env>/<aws-region>/<product>/alerts/terraform.tfstate" in
bucket "<tf-state-bucket>" with lock table "<tf-state-lock-table>".

### What the team wants alerted
Paste the team's list here. Use these buckets:

- RDS instances (list dbinstanceidentifier values + any CPU/memory/disk
  thresholds they want overridden from defaults)
- SQS queues (queue_name + size/age thresholds)
- Load balancers (elb_name)
- Kubernetes namespaces/clusters (kube_namespace, kube_cluster_name)
- Kafka clusters (cluster_name, broker_id)
- Lambda functions (functionname)
- API Gateway APIs (apiname)
- HTTP endpoints to synth-check (url)
- Redis clusters (cache_cluster_id)
- SSL certs to watch (host)
- Anything else — treat as `custom_alerts` with a user-supplied PromQL
  expression.

### Contact routing
- Email: <team-dl@example.com>
- Slack webhook: <slack-url>
- Pager webhook: <pager-url>

### Mute timings (optional)
Example: silence all alerts weekdays 22:00–07:00 Asia/Kolkata.

### Deliverable
Create ONLY these two files:
  products/<env>/<aws-region>/<env-tier>/<product>/backend.tfvars
  products/<env>/<aws-region>/<env-tier>/<product>/terraform.tfvars

In terraform.tfvars:
- enabled_modules = [ "notifications", <only the modules the team needs> ]
- contact_point_name = "<team>-<product>-<env>-<random_suffix>" (exact)
- Populate only the tfvars maps for the enabled modules. Do NOT emit
  empty maps for modules that are not enabled.
- For each map entry, set `labels` to the exact Prometheus labels that
  scope the alert to the team's resources (e.g. kube_cluster_name,
  dbinstanceidentifier, queue_name).

Do NOT invent metric names, thresholds, or labels. If a field is not
provided, STOP and ask me instead of guessing.

Do NOT modify anything under modules/ or the repo root — this prompt
is workspace-only.

Run `terraform fmt -recursive` on the two new files and report the
paths.
```

---

## Summary

- **Part 1** goes in once at session start — it sets Claude up with the full architecture, tech stack, naming rules, and working rules.
- **Part 2** has 8 tasks, each self-contained with goal, prerequisite, exact prompt, expected output, and test step. Together they build the whole repo.
- **Part 3** is the reusable onboarding prompt for new products — no code changes needed, just tfvars.

Every PromQL expression in Tasks 4 and 5 is pinned verbatim from the live repo — no drift, no invented metric names. Every secret, URL and account ID in the examples is a placeholder.
