# Rebuild Prompts — Datadog Alerts Terraform Repository

Parallel to the Grafana version, but targets **Datadog monitors** (and synthetics / downtimes / SLOs) via the `DataDog/datadog` Terraform provider. Datadog's model is NOT the same as Grafana's — different primitives, different query language, different notification routing — so these prompts are not a find/replace of the Grafana ones.

**Hard rule baked into every prompt:** Claude must not assume Datadog metric names, resource attributes, monitor types, or notification syntax. Before writing any resource, Claude must either:

- fetch the relevant page under `registry.terraform.io/providers/DataDog/datadog/latest/docs/` and the matching integration page under `docs.datadoghq.com/integrations/`, and cite the URL; or
- STOP and ask you to confirm.

**How to use:**

1. Paste **Part 1 — Master prompt** once at the start of a fresh Claude session.
2. Paste the tasks in **Part 2** one by one. Only move on after each task's test step passes.
3. **Part 3** is the reusable onboarding prompt for new product workspaces.

---

## PART 1 — Master prompt (paste once at session start)

```
You are helping me build a Terraform repository whose ONLY purpose is to
manage Datadog monitoring resources via the `DataDog/datadog` Terraform
provider. It does not manage Grafana rules, Prometheus-operator rules,
CloudWatch alarms, or anything else. Every alert becomes a Datadog
resource:

- `datadog_monitor` for metric / query / log / event / composite alerts
- `datadog_synthetics_test` for HTTP, gRPC, SSL and multi-step checks
- `datadog_downtime_schedule` for recurring mute windows
- `datadog_service_level_objective` for SLO-based alerting
- Notification routing is DONE INLINE in each monitor's `message` field
  using `@handle` mentions (e.g. `@slack-prd-alerts`, `@pagerduty-team`,
  `@team-dl@example.com`). There is no `contact_point` resource.

## Hard rule — DO NOT ASSUME ANYTHING ABOUT DATADOG

Datadog's metric names, monitor types, query syntax, synthetics API, and
provider schema change. You must not guess any of them. Before writing
ANY Datadog resource:

1. Fetch the provider doc page for that resource under
   `https://registry.terraform.io/providers/DataDog/datadog/latest/docs/resources/<resource>`
   and use ONLY attributes listed there.
2. For any metric name (e.g. `aws.rds.cpuutilization`), fetch the matching
   Datadog integration page at
   `https://docs.datadoghq.com/integrations/<integration>/` (the
   "Data Collected" / "Metrics" section lists every metric the
   integration emits) and cite the URL in a code comment above the
   resource.
3. For monitor types (metric alert, query alert, service check, log
   alert, event-v2 alert, trace-analytics alert, composite, process
   alert, rum alert, audit alert, slo alert) and for Datadog monitor
   query syntax (e.g. `avg(last_5m):avg:aws.rds.cpuutilization{...} by {dbinstanceidentifier} > 80`),
   fetch `https://docs.datadoghq.com/monitors/types/metric/` or the
   corresponding type page and cite it.
4. For synthetics (HTTP, gRPC, SSL), fetch
   `https://docs.datadoghq.com/synthetics/api_tests/` and the provider
   resource page for `datadog_synthetics_test`.
5. If you cannot find a URL that confirms the metric name, attribute
   name, or query shape, STOP and ask me. Do NOT invent a name that
   "looks right".

In user-visible output and in TF comments above each resource, cite the
URL(s) you consulted so I can review. One line is enough:
`# verified: https://docs.datadoghq.com/integrations/amazon_rds/#data-collected`

## Tech stack (pin these versions after verifying on the Terraform registry)

- Terraform >= 1.10.4
- Provider `DataDog/datadog` — pin the current major.minor you verify on
  `https://registry.terraform.io/providers/DataDog/datadog/latest`
- Provider `hashicorp/aws` = 6.0.0 (for Secrets Manager + S3 backend)
- Remote state: S3 + DynamoDB lock table

## Repo layout

.
├── providers.tf        # datadog + aws providers, empty S3 backend
├── data.tf             # reads Datadog api_key + app_key from AWS Secrets Manager
├── main.tf             # wires every module, gated by enabled_modules
├── variables.tf        # all root inputs
├── README.md
├── modules/            # one folder per alert family (see table below)
└── products/           # tfvars-only workspaces, one per env/product

## Modules

| enabled_modules slug  | Folder                              | Primary resource            | Notes |
|-----------------------|-------------------------------------|-----------------------------|-------|
| notifications         | modules/notifications               | (none — outputs handle map) | Produces the notification-handle string each monitor pastes into its `message`. No Datadog resource is created here. |
| downtimes             | modules/downtimes                   | `datadog_downtime_schedule` | Equivalent of Grafana mute_timings. |
| message_template      | modules/message_template            | (none — outputs strings)    | Datadog has no shared template resource; this module produces reusable `message` prefixes/suffixes via Terraform locals / outputs. |
| kafka                 | modules/kafka                       | `datadog_monitor`           | AWS MSK via Datadog AWS integration. |
| k8s_alerts            | modules/kubernetes                  | `datadog_monitor`           | Datadog Kubernetes integration + kube-state-metrics. |
| lb_alerts             | modules/loadbalancer                | `datadog_monitor`           | AWS ELB/ALB/NLB integration. |
| rds_alerts            | modules/rds                         | `datadog_monitor`           | AWS RDS/Aurora integration. |
| sqs_alerts            | modules/sqs                         | `datadog_monitor`           | AWS SQS integration. |
| ses_alerts            | modules/ses                         | `datadog_monitor`           | AWS SES integration. |
| api_alerts            | modules/apigateway                  | `datadog_monitor`           | AWS API Gateway integration. |
| lambda_alerts         | modules/lambda                      | `datadog_monitor`           | AWS Lambda integration. |
| endpoints_alerts      | modules/endpoint_monitoring         | `datadog_synthetics_test`   | HTTP synthetics (NOT a metric monitor). |
| grpc_endpoints_alerts | modules/grpc_endpoint_monitoring    | `datadog_synthetics_test`   | gRPC synthetics subtype. |
| redis_alerts          | modules/redis                       | `datadog_monitor`           | AWS ElastiCache integration. |
| ssl_alerts            | modules/ssl                         | `datadog_synthetics_test`   | SSL synthetics test (expiry). |
| karpenter_alerts      | modules/karpenter                   | `datadog_monitor`           | Datadog OpenMetrics check or integration. VERIFY which. |
| custom_queries        | modules/custom_queries              | `datadog_monitor`           | Escape hatch: arbitrary `query` + `type`. |

For each typed module, the exact Datadog metric name, query template,
monitor `type`, and any default thresholds MUST come from the integration
page you fetched. If an integration page does not list the metric, STOP
and ask.

## How the parts connect

products/<env>/<region>/<env-tier>/<product>/terraform.tfvars
    └─► root main.tf (module "<slug>" gated by enabled_modules)
            └─► one or more `datadog_monitor` (or `datadog_synthetics_test`)
                    └─► `message` field contains notification handles
                        (e.g. "@slack-prd-alerts @pagerduty-team") plus
                        a human-readable summary and the template vars
                        (`{{#is_alert}}`, `{{value}}`, `{{threshold}}`,
                        `{{host.name}}`, etc.).
                    └─► monitor_thresholds { critical = ... ; warning = ... }
                    └─► tags = [ "team:<team>", "product:<product>",
                                 "env:<env>", "managed_by:terraform" ]

## Auth and secrets

Datadog provider needs BOTH:
- `api_key` (DD_API_KEY)
- `app_key` (DD_APP_KEY)
- `api_url` (region-scoped — e.g. `https://api.datadoghq.com` for US1,
  `https://api.datadoghq.eu` for EU1; VERIFY on
  `https://docs.datadoghq.com/getting_started/site/` which site the
  target org uses).

Both keys are stored as ONE JSON secret in AWS Secrets Manager:
  { "api_key": "<...>", "app_key": "<...>" }

Read them in `data.tf` via `aws_secretsmanager_secret_version`, then
pass to the provider:

  provider "datadog" {
    api_key = local.datadog_api_key
    app_key = local.datadog_app_key
    api_url = var.datadog_api_url
  }

VERIFY the exact provider argument names against
`https://registry.terraform.io/providers/DataDog/datadog/latest/docs`
before writing.

## Notification routing

Datadog does not have a "contact point" resource. Routing is done by
putting `@handle` mentions in the monitor's `message`. The handle
types are:

- `@slack-<workspace>-<channel>`  (Slack integration configured in Datadog UI)
- `@pagerduty-<service-name>`     (PagerDuty integration configured in UI)
- `@webhook-<name>`               (Webhook integration configured in UI)
- `@someone@example.com`          (Email — any address)
- `@teams-<channel>`              (Microsoft Teams integration)

The `modules/notifications` module in this repo produces a single
`notification_handles` string (joined with spaces) from a map input, so
every monitor can append `${var.notification_handles}` to its message
without hardcoding.

VERIFY the `@handle` syntax against
`https://docs.datadoghq.com/monitors/notify/`.

## Security

- `api_key` and `app_key`: AWS Secrets Manager only. Never in tfvars or
  `.tf` files. IAM role needs `secretsmanager:GetSecretValue`.
- `app_key` in particular grants broad org access — scope to a dedicated
  service account where possible.
- Slack / PagerDuty / webhook integrations are configured ONCE in the
  Datadog UI; this repo only references them by handle name.
- Remote state: encrypted S3 + DynamoDB lock.
- Never print secrets in `outputs` or in monitor `message` fields.

## Deployment

One workspace per product. Same flow as Grafana:

  cd products/<env>/<region>/<env-tier>/<product>
  terraform init -backend-config=backend.tfvars
  terraform plan  -var-file=terraform.tfvars
  terraform apply -var-file=terraform.tfvars

## Naming and tagging rules (non-negotiable)

- Every monitor and synthetic MUST carry these tags:
    team:<team_name>
    product:<product>
    env:<environments>
    managed_by:terraform
    module:<module-slug>
- Monitor `name` format:
    "[${env}] ${alert_name} ${severity} — ${product}"
- The notification handle string is composed in modules/notifications
  from `var.notification_targets` and reused everywhere.

## Working rules for you (Claude)

- Before writing any Datadog resource, fetch the provider doc page AND
  the relevant integration/metrics page, and cite URLs in a `# verified:`
  comment above the resource.
- If a URL you need is not fetchable, STOP and ask me — do not guess.
- If an integration page does not list a metric by the name you expect,
  STOP and ask — do not substitute a "close" name.
- Use placeholders (`<...>`) for anything secret or environment-specific.
- At the end of every task, run `terraform fmt -recursive` and
  `terraform validate` and report any errors before I move on.
- If a task prompt conflicts with this master prompt, STOP and ask which
  wins. Do not silently resolve it.

Acknowledge this master prompt by listing the modules back to me AND by
listing the first three URLs you will fetch before Task 1, then wait for
the first task.
```

---

## PART 2 — Task-by-task build (paste in order)

### Task 1 — Scaffold

**Goal:** empty repo structure.

**Prerequisites:** master prompt pasted.

**Prompt to paste:**

```
Task 1 — Scaffold.

Create:
- `.gitignore` with `.terraform/`, `*.tfstate`, `*.tfstate.*`,
  `.terraform.lock.hcl`, `*.tfplan`, `crash.log`, `override.tf`,
  `override.tf.json`, `*_override.tf`, `*_override.tf.json`.
- Empty root files: `providers.tf`, `data.tf`, `main.tf`, `variables.tf`.
- Empty dirs with `.gitkeep`: `modules/`, `products/`.
- `README.md` skeleton with H2 sections: Purpose, Repo layout, Modules,
  Workspaces, How to add a new monitor, How to onboard a new product.

Do not create any module subdirectory or any tfvars yet.
```

**Expected output:** files and empty folders.

**Test:** `ls -la` shows them; nothing else.

---

### Task 2 — Root plumbing (providers, data, variables, main wiring)

**Goal:** provider + Secrets Manager wiring + module wiring, all gated by `enabled_modules`.

**Prerequisites:** Task 1.

**Prompt to paste:**

```
Task 2 — Root plumbing.

BEFORE writing, fetch and skim:
- https://registry.terraform.io/providers/DataDog/datadog/latest/docs
  (confirm current major.minor version, provider argument names).
- https://docs.datadoghq.com/getting_started/site/ (confirm the list
  of valid `api_url` values per Datadog site).
- https://registry.terraform.io/providers/hashicorp/aws/6.0.0/docs/data-sources/secretsmanager_secret_version

Cite those URLs at the top of providers.tf and data.tf in comments.

### providers.tf
terraform {
  required_version = ">= 1.10.4"
  required_providers {
    datadog = { source = "DataDog/datadog", version = "<pinned-after-verification>" }
    aws     = { source = "hashicorp/aws",   version = "6.0.0" }
  }
  backend "s3" {}
}

provider "datadog" {
  api_key = local.datadog_api_key
  app_key = local.datadog_app_key
  api_url = var.datadog_api_url
}

### data.tf
data "aws_secretsmanager_secret_version" "datadog_auth" {
  secret_id = var.datadog_secret_name
}

locals {
  datadog_auth_json = jsondecode(data.aws_secretsmanager_secret_version.datadog_auth.secret_string)
  datadog_api_key   = local.datadog_auth_json.api_key
  datadog_app_key   = local.datadog_auth_json.app_key
}

### variables.tf
Declare:

- Globals: `enabled_modules` (set(string), default = full module list),
  `team_name`, `product`, `environments`, `random_suffix` (any),
  `datadog_api_url` (string, no default — MUST be set per workspace),
  `datadog_secret_name` (string).

- Shared tags:
  `extra_tags` = map(string), default = {}. Every monitor merges these
  on top of the required tags.

- Notifications:
  `notification_targets` = list(string), default = [].
    Each entry is a Datadog handle WITHOUT the leading `@`, e.g.
    "slack-prd-alerts" or "pagerduty-team-x" or
    "someone@example.com". The notifications module prefixes `@`.

- Downtimes (scheduled mutes):
  `downtime_schedules` = map(object(...)) default = {}.
  Fetch https://registry.terraform.io/providers/DataDog/datadog/latest/docs/resources/downtime_schedule
  and declare the object shape EXACTLY matching the resource's
  attributes (scope, recurring_schedule { rrule, start, timezone },
  monitor_identifier, mute_first_recovery_notification, etc.). Cite
  the URL in a comment.

- Message templates:
  `message_templates` = map(string), default = {}.
    Values are message-body snippets (e.g. runbook URLs, escalation
    text) that monitors can reference via output.

- Per-alert-family maps (one per module slug that creates monitors).
  For each family, declare a variable of type:

      map(object({
        warning  = optional(object({ threshold=number }))
        critical = object({ threshold=number })
        evaluation_window = optional(string, "last_5m")
        scope_tags        = optional(map(string), {})
        notify_no_data    = optional(bool, false)
        no_data_timeframe = optional(number, null)
        require_full_window = optional(bool, true)
        renotify_interval = optional(number, 0)
        priority          = optional(number, 3)
        downtime_schedule = optional(string, null)
        extra_tags        = optional(map(string), {})
      }))
      default = {}

  VARIABLE NAMES to declare (one per module slug):
  kafka_lag, kafka_partition_offline, kafka_cpu, kafka_disk,
  kafka_memory,
  k8s_pod_cpu, k8s_pod_memory, k8s_pod_restarts, k8s_crashloopbackoff,
  k8s_imagepullbackoff, k8s_pv_usage, k8s_node_cpu, k8s_node_memory,
  k8s_node_disk, k8s_oomkilled, k8s_node_not_ready,
  lb_latency, lb_5xx_errors, lb_4xx_errors, lb_healthy_hosts,
  lb_unhealthy_hosts, lb_request_rate,
  rds_cpu, rds_memory, rds_connections, rds_diskusage,
  rds_read_latency, rds_write_latency, rds_replica_lag,
  sqs_queue_age, sqs_queue_size,
  ses_bounce_rate, ses_complaint_rate,
  api_4xx, api_5xx, api_latency,
  lambda_errors, lambda_throttles, lambda_duration,
  redis_cpu, redis_memory, redis_connections, redis_cache_hit_rate,
  karpenter_disruption_failures, karpenter_nodepool_exhaustion.

- Synthetic configs (different shape):
  `endpoint_configs`, `grpc_configs`, `ssl_configs` — each a
  `map(object(...))` whose fields match the attributes on
  `datadog_synthetics_test` per the provider docs. Fetch and cite
  https://registry.terraform.io/providers/DataDog/datadog/latest/docs/resources/synthetics_test
  before declaring.

- Custom:
  `custom_monitors` = map(object({
    type                = string     # metric alert / query alert / log alert / etc.
    query               = string     # full Datadog query, as-is
    message             = string
    warning_threshold   = optional(number)
    critical_threshold  = number
    evaluation_window   = optional(string, "last_5m")
    notify_no_data      = optional(bool, false)
    no_data_timeframe   = optional(number, null)
    require_full_window = optional(bool, true)
    renotify_interval   = optional(number, 0)
    priority            = optional(number, 3)
    downtime_schedule   = optional(string, null)
    extra_tags          = optional(map(string), {})
  }))
  default = {}

### main.tf

Declare ONE `module` block per slug from the master prompt's table.
Each:
- source = "./modules/<folder>"
- depends_on = [module.notifications]  (except for notifications
  and message_template themselves)
- passes team_name, product, environments, random_suffix, extra_tags,
  the notification handles output from module.notifications, and its
  own alert map(s) / configs
- providers = { datadog = datadog }
- count = contains(var.enabled_modules, "<slug>") ? 1 : 0

Run `terraform fmt -recursive` at the end.
Do NOT run `terraform init` yet.
```

**Expected output:** root `.tf` files populated; `main.tf` has one module block per slug, all `count`-gated.

**Test:** `terraform fmt -check -recursive` clean.

---

### Task 3 — `modules/notifications` and `modules/downtimes`

**Goal:** the two support modules every alert module depends on.

**Prerequisites:** Task 2.

**Prompt to paste:**

```
Task 3 — modules/notifications and modules/downtimes.

BEFORE writing downtimes, fetch and cite:
- https://registry.terraform.io/providers/DataDog/datadog/latest/docs/resources/downtime_schedule
- https://docs.datadoghq.com/monitors/notify/downtimes/

### modules/notifications
No Datadog resource is created here. This module takes a list of handle
names and emits the handle string every monitor will paste into its
`message`.

variables.tf:
  variable "notification_targets" { type = list(string), default = [] }

outputs.tf:
  output "handles" {
    value = join(" ", [for t in var.notification_targets : "@${t}"])
  }

Also expose empty-safe:
  output "handles_or_empty" {
    value = length(var.notification_targets) > 0 ? join(" ", [for t in var.notification_targets : "@${t}"]) : ""
  }

### modules/downtimes
variables.tf: `downtime_schedules` (same shape as root).

main.tf:
Create one `datadog_downtime_schedule` per map entry. Use ONLY the
attributes documented at
https://registry.terraform.io/providers/DataDog/datadog/latest/docs/resources/downtime_schedule
and cite the URL in a comment above the resource.

Also emit:
  output "downtime_ids" {
    value = { for k, v in datadog_downtime_schedule.this : k => v.id }
  }

So that alert modules can reference a downtime by name when the user
set `downtime_schedule = "<name>"` on an alert entry.

Run `terraform fmt`.
```

**Expected output:** `modules/notifications/{variables.tf, outputs.tf}` and `modules/downtimes/{providers.tf, variables.tf, main.tf, outputs.tf}` with the `datadog_downtime_schedule` cite.

**Test:** `terraform init -backend=false && terraform validate` clean.

---

### Task 4 — Pattern-setter module (`modules/rds`)

**Goal:** build one typed module end-to-end. Every other typed module copies this. RDS is chosen because its Datadog metrics are well-documented.

**Prerequisites:** Task 3.

**Prompt to paste:**

```
Task 4 — modules/rds (pattern every typed metric-monitor module follows).

BEFORE writing, fetch and cite:
- https://registry.terraform.io/providers/DataDog/datadog/latest/docs/resources/monitor
  (confirm all attribute names: name, type, query, message, tags,
  monitor_thresholds { critical, warning, critical_recovery,
  warning_recovery, ok, unknown }, notify_no_data, no_data_timeframe,
  require_full_window, renotify_interval, priority, evaluation_delay,
  include_tags, new_group_delay, timeout_h, escalation_message,
  notify_audit, locked, restricted_roles).
- https://docs.datadoghq.com/integrations/amazon_rds/
  Find the exact Datadog metric names for:
    - CPU utilization
    - freeable memory
    - database connections
    - free storage space / total storage / disk usage
    - read latency / write latency
    - replica lag
  Cite the URL and the exact metric names you found. If a metric you
  need is NOT listed on that page, STOP and ask me.

- https://docs.datadoghq.com/monitors/types/metric/
  Confirm monitor type values (`"metric alert"` vs `"query alert"`) and
  the correct query template shape:
    "<FUNCTION>(<EVALUATION_WINDOW>):<AGGREGATION>:<METRIC>{<SCOPE>} by {<GROUP>} <OPERATOR> <THRESHOLD>"

### modules/rds files
providers.tf, variables.tf, main.tf.

variables.tf re-declares team_name, product, environments, random_suffix,
extra_tags, notification_handles (string from module.notifications),
downtime_ids (map from module.downtimes), plus the RDS alert maps from
the root (rds_cpu, rds_memory, rds_connections, rds_diskusage,
rds_read_latency, rds_write_latency, rds_replica_lag).

main.tf pattern (shown for rds_cpu; repeat for each map, swapping
metric name and query shape; put a `# verified: <integration URL>`
above each resource):

  # verified: https://docs.datadoghq.com/integrations/amazon_rds/#data-collected
  # verified: https://registry.terraform.io/providers/DataDog/datadog/latest/docs/resources/monitor
  resource "datadog_monitor" "rds_cpu" {
    for_each = var.rds_cpu

    type = "metric alert"
    name = "[${var.environments}] rds_cpu ${each.key} — ${var.product}"

    query = format(
      "avg(%s):avg:aws.rds.cpuutilization{%s} by {dbinstanceidentifier} > %s",
      each.value.evaluation_window,
      join(",", [for k, v in each.value.scope_tags : "${k}:${v}"]),
      each.value.critical.threshold
    )

    message = <<-EOT
      RDS CPU high on {{dbinstanceidentifier.name}}.
      Current: {{value}}  Threshold: {{threshold}}
      ${var.notification_handles}
    EOT

    monitor_thresholds {
      critical = each.value.critical.threshold
      warning  = try(each.value.warning.threshold, null)
    }

    tags = concat(
      ["team:${var.team_name}", "product:${var.product}",
       "env:${var.environments}", "managed_by:terraform",
       "module:rds_alerts"],
      [for k, v in merge(var.extra_tags, each.value.extra_tags) : "${k}:${v}"]
    )

    notify_no_data      = each.value.notify_no_data
    no_data_timeframe   = each.value.no_data_timeframe
    require_full_window = each.value.require_full_window
    renotify_interval   = each.value.renotify_interval
    priority            = each.value.priority
    include_tags        = true
  }

Repeat for the other RDS maps, each time citing the integration page
and using the EXACT metric name documented there. Example metric names
to look up and confirm (do NOT paste these without verifying on the
integration page):
  - freeable memory
  - database connections
  - free storage space (percent calculation if needed)
  - read / write latency
  - replica lag

If any of those metrics is not in the Amazon RDS integration's metric
catalog, STOP and ask me.

Run `terraform fmt` and `terraform init -backend=false &&
terraform validate`. Report any errors.
```

**Expected output:** `modules/rds/{providers.tf, variables.tf, main.tf}` with one `datadog_monitor` per map, each with a `# verified:` citation line.

**Test:** `terraform init -backend=false && terraform validate` clean.

---

### Task 5 — Remaining typed metric-monitor modules

**Goal:** build the other typed modules (kafka, k8s, loadbalancer, sqs, ses, apigateway, lambda, redis, karpenter) by copying the RDS pattern. **Each requires its own integration-page verification.**

**Prerequisites:** Task 4.

**Prompt to paste:**

```
Task 5 — Remaining typed metric-monitor modules.

For EACH module below, before writing any resource:

1. Fetch the Datadog integration page for the underlying service.
2. Find each metric name you need; cite the URL and exact name in a
   `# verified:` comment above the resource.
3. If a metric is NOT documented on that page, STOP and ask — do NOT
   invent a name.

Module → integration URL to fetch:

- modules/kafka                → https://docs.datadoghq.com/integrations/amazon_msk/
- modules/kubernetes           → https://docs.datadoghq.com/integrations/kubernetes/  AND
                                 https://docs.datadoghq.com/integrations/kubernetes_state_core/
- modules/loadbalancer         → https://docs.datadoghq.com/integrations/amazon_elb/  AND
                                 https://docs.datadoghq.com/integrations/amazon_nlb/  AND
                                 https://docs.datadoghq.com/integrations/amazon_alb/
- modules/sqs                  → https://docs.datadoghq.com/integrations/amazon_sqs/
- modules/ses                  → https://docs.datadoghq.com/integrations/amazon_ses/
- modules/apigateway           → https://docs.datadoghq.com/integrations/amazon_api_gateway/
- modules/lambda               → https://docs.datadoghq.com/integrations/amazon_lambda/
- modules/redis                → https://docs.datadoghq.com/integrations/amazon_elasticache/
- modules/karpenter            → fetch https://docs.datadoghq.com/integrations/karpenter/
                                 if that page does not exist, STOP and
                                 ask me whether we scrape Karpenter via
                                 OpenMetrics check or via a custom
                                 integration.

For each module:
- providers.tf, variables.tf (re-declare the map variables it owns),
  main.tf (one `datadog_monitor` per map, following the RDS pattern
  from Task 4 — same query shape, same tags, same message template,
  same `monitor_thresholds` block, same handle injection).
- Monitor name: `"[${env}] <alert_name> ${each.key} — ${product}"`.
- Tags include `module:<slug>`.

For log-based or event-based alerts (none in the default module set,
but karpenter MIGHT need `log alert` if the user chose to scrape via
logs): confirm the monitor `type` value on
https://docs.datadoghq.com/monitors/types/log/ before writing and cite
the URL.

Do NOT create modules/endpoint_monitoring, modules/grpc_endpoint_monitoring
or modules/ssl in this task — they use `datadog_synthetics_test` and have
a very different schema. They are Task 6.

Run `terraform fmt -recursive` and `terraform validate` at the end.
Report any metric you could not find on an integration page.
```

**Expected output:** nine new module folders, each monitor annotated with its integration-page citation.

**Test:** `terraform fmt -check -recursive` and `terraform init -backend=false && terraform validate` clean.

---

### Task 6 — Synthetics modules (`endpoint_monitoring`, `grpc_endpoint_monitoring`, `ssl`)

**Goal:** build the three synthetics-based modules.

**Prerequisites:** Task 5.

**Prompt to paste:**

```
Task 6 — Synthetics modules.

BEFORE writing anything, fetch and cite:
- https://registry.terraform.io/providers/DataDog/datadog/latest/docs/resources/synthetics_test
- https://docs.datadoghq.com/synthetics/api_tests/http_tests/
- https://docs.datadoghq.com/synthetics/api_tests/grpc_tests/
- https://docs.datadoghq.com/synthetics/api_tests/ssl_tests/
- https://docs.datadoghq.com/synthetics/api_tests/#test-locations
  (so we know the valid `locations = [...]` values per Datadog site)

Then create three modules, each with providers.tf, variables.tf, main.tf.

### Shared pattern — every synthetic test has:
- `name`, `type` (api / browser / multi), `subtype` (http / grpc /
  ssl / tcp / dns / ...), `status` ("live" / "paused"),
  `message` (same handle injection pattern as the metric monitors),
  `tags = [...]`,
  `locations = [...]`,
  `request_definition { ... }`,
  `assertion { type, operator, target, ... }` (one or more),
  `options_list { tick_every, retry { count, interval }, monitor_options { renotify_interval } }`.

Use ONLY attribute names listed on the provider doc page. Cite the
URL above each resource.

### modules/endpoint_monitoring
Variable: `endpoint_configs = map(object({
  url               = string
  method            = optional(string, "GET")
  expected_status   = optional(number, 200)
  tick_every        = optional(number, 60)
  locations         = list(string)
  message_targets   = optional(list(string), [])
  tags              = optional(map(string), {})
}))`.

Create one `datadog_synthetics_test` per entry with:
  type    = "api"
  subtype = "http"
  request_definition { method = ..., url = ... }
  assertion { type = "statusCode", operator = "is", target = <expected_status> }

### modules/grpc_endpoint_monitoring
Variable: `grpc_configs = map(object({
  host           = string
  port           = number
  service        = string            # gRPC service name
  method         = optional(string)  # for unary health checks, often empty
  tick_every     = optional(number, 60)
  locations      = list(string)
  message_targets = optional(list(string), [])
  tags           = optional(map(string), {})
}))`.

Create one `datadog_synthetics_test` per entry with:
  type    = "api"
  subtype = "grpc"
  request_definition { host = ..., port = ..., service = ..., method = ... }
  assertion { type = "grpcHealthcheckStatus", operator = "is", target = 1 }
  (VERIFY the exact assertion type / target on the gRPC synthetics
   doc page — cite the URL.)

### modules/ssl
Variable: `ssl_configs = map(object({
  host              = string
  port              = optional(number, 443)
  days_warning      = optional(number, 30)
  days_critical     = optional(number, 7)
  tick_every        = optional(number, 3600)
  locations         = list(string)
  message_targets   = optional(list(string), [])
  tags              = optional(map(string), {})
}))`.

Create one `datadog_synthetics_test` per entry:
  type    = "api"
  subtype = "ssl"
  request_definition { host = ..., port = ... }
  assertion { type = "certificate", operator = "isInMoreThan", target = <days_warning> }
  (plus a second assertion for critical if the API supports two levels;
   otherwise document that `days_critical` is advisory only and alerts
   fire at `days_warning`. Cite the SSL synthetics doc page.)

Tag every synthetic with the same `team:/product:/env:/managed_by:` set.

Run `terraform fmt -recursive` and `terraform validate`.
```

**Expected output:** three module folders using `datadog_synthetics_test`.

**Test:** `terraform init -backend=false && terraform validate` clean.

---

### Task 7 — `custom_queries` (escape hatch) and `message_template`

**Goal:** generic arbitrary-query module plus the shared-message module.

**Prerequisites:** Task 4.

**Prompt to paste:**

```
Task 7 — modules/custom_queries and modules/message_template.

BEFORE writing custom_queries, re-fetch and cite:
- https://registry.terraform.io/providers/DataDog/datadog/latest/docs/resources/monitor
- https://docs.datadoghq.com/monitors/types/   (list of monitor types)

### modules/message_template
No Datadog resource. Exposes a reusable map of named message snippets
so monitors can `format("%s\n%s\n%s", var.notification_handles,
module.message_template.snippets["runbook"], ...)`.

variables.tf:
  variable "message_templates" { type = map(string), default = {} }

outputs.tf:
  output "snippets" { value = var.message_templates }

### modules/custom_queries
variables.tf re-declares team_name, product, environments, random_suffix,
extra_tags, notification_handles, downtime_ids, plus `custom_monitors`
with the same shape as the root variable.

main.tf:

  # verified: https://registry.terraform.io/providers/DataDog/datadog/latest/docs/resources/monitor
  resource "datadog_monitor" "custom" {
    for_each = var.custom_monitors

    type  = each.value.type
    name  = "[${var.environments}] ${each.key} — ${var.product}"
    query = each.value.query   # as-is, no templating

    message = "${each.value.message}\n\n${var.notification_handles}"

    monitor_thresholds {
      critical = each.value.critical_threshold
      warning  = each.value.warning_threshold
    }

    tags = concat(
      ["team:${var.team_name}", "product:${var.product}",
       "env:${var.environments}", "managed_by:terraform",
       "module:custom_queries"],
      [for k, v in merge(var.extra_tags, each.value.extra_tags) : "${k}:${v}"]
    )

    notify_no_data      = each.value.notify_no_data
    no_data_timeframe   = each.value.no_data_timeframe
    require_full_window = each.value.require_full_window
    renotify_interval   = each.value.renotify_interval
    priority            = each.value.priority
    include_tags        = true
  }

The user supplies the FULL Datadog query string (no templating), so
you are not responsible for metric-name correctness here — the
user's tfvars is. But DO include a note in the module's README
telling tfvars authors they must verify metric names on the
integration page themselves.

Run `terraform fmt -recursive` and `terraform validate`.
```

**Expected output:** `modules/custom_queries/` and `modules/message_template/` created.

**Test:** `terraform init -backend=false && terraform validate` clean.

---

### Task 8 — First product workspace + docs

**Goal:** one real tfvars workspace that exercises `notifications` + `custom_queries`, plus both READMEs.

**Prerequisites:** Tasks 1–7.

**Prompt to paste:**

```
Task 8 — First product workspace and docs.

### products/<env>/<region>/<env-tier>/<product>/backend.tfvars

bucket         = "<tf-state-bucket>"
key            = "<env>/<region>/<product>/datadog-alerts/terraform.tfstate"
region         = "<aws-region>"
encrypt        = true
dynamodb_table = "<tf-state-lock-table>"

### products/<env>/<region>/<env-tier>/<product>/terraform.tfvars

team_name           = "<team>"
product             = "<product>"
environments        = "<env>"
random_suffix       = "<region-or-cluster-tag>"
datadog_api_url     = "<https://api.datadoghq.com | https://api.datadoghq.eu | ...>"  # per Datadog site
datadog_secret_name = "<aws-secretsmanager-secret-name-with-{\"api_key\":\"…\",\"app_key\":\"…\"}>"
enabled_modules     = ["notifications", "custom_queries"]

notification_targets = [
  "slack-<workspace>-<channel>",
  "pagerduty-<service>",
  "<owner@example.com>",
]

custom_monitors = {
  example_rate_too_high = {
    type               = "metric alert"
    query              = "avg(last_5m):sum:my.custom.rate{env:<env>}.as_rate() > 100"
    message            = "Rate of my_custom_metric is high on {{host.name}}. Investigate."
    warning_threshold  = 10
    critical_threshold = 100
    evaluation_window  = "last_5m"
    priority           = 2
  }
}

### README.md (root)

Fill in the H2 sections from Task 1:
- Purpose
- Repo layout tree
- Modules table (slug + integration source URL + which Datadog resource
  it creates)
- Workspaces: init/plan/apply flow
- How to add a new monitor: add a key to the matching tfvars map, or
  use `custom_monitors`. Remind authors that custom queries must cite
  the Datadog integration page for the metric they use.
- How to onboard a new product: point to Part 3.

### products/readme.md

Author guide:
- How to find a Datadog metric's exact name: Metric Explorer in the
  Datadog UI, or the integration page under
  https://docs.datadoghq.com/integrations/<name>/.
- How to find valid `@handle` notification targets: Datadog UI →
  Integrations → Slack/PagerDuty/Webhooks.
- How to pick `datadog_api_url` per Datadog site.
- The tag and naming conventions (every monitor gets
  team/product/env/managed_by/module tags; name format is
  `"[${env}] <alert> ${each.key} — ${product}"`).

Run `terraform fmt -recursive`. Do NOT run init/apply — report the
two tfvars paths back and I'll run them against a sandbox Datadog org.
```

**Expected output:** one workspace under `products/` and two README files.

**Test:** `terraform fmt -check -recursive` clean. From the workspace dir, you (the human) run `terraform init -backend-config=backend.tfvars && terraform validate && terraform plan -var-file=terraform.tfvars` against a sandbox Datadog org.

---

## PART 3 — Onboarding prompt (reuse for every new workspace)

Paste when a team asks for Datadog alerts for a new product.

```
Onboard a new product workspace in the Datadog alerts Terraform repo.

### Identity
team_name     = "<team>"
product       = "<product>"
environments  = "<env>"
random_suffix = "<region-or-cluster-tag>"
aws_region    = "<aws-region>"

### Datadog
datadog_api_url     = "<https://api.datadoghq.com | .eu | .us3. | .us5. | .ap1. | ...>"
datadog_secret_name = "<aws-secretsmanager-secret-with-{\"api_key\":\"…\",\"app_key\":\"…\"}>"

### State
Use S3 key "<env>/<aws-region>/<product>/datadog-alerts/terraform.tfstate"
in bucket "<tf-state-bucket>" with lock table "<tf-state-lock-table>".

### What the team wants alerted
Paste the team's list here, bucketed by source. For each item:
- RDS instance → give me `dbinstanceidentifier`.
- SQS queue   → give me `queuename`.
- Load balancer → `loadbalancer` tag value (Datadog uses `loadbalancer`,
  not `elb_name`; VERIFY on the amazon_elb integration page).
- K8s namespace/cluster → `kube_namespace` + `kube_cluster_name`.
- Kafka cluster → `clustername` / `broker_id` (VERIFY on amazon_msk
  integration page).
- Lambda function → `functionname`.
- API Gateway   → `apiname`.
- HTTP endpoint to synth-check → URL + expected status + locations.
- Redis cluster → `cacheclusterid`.
- SSL host → hostname + days_warning + days_critical.
- Anything else → `custom_monitors` entry with a user-supplied query.

### Notification routing
- Slack: `slack-<workspace>-<channel>` (must already be set up in
  Datadog UI → Integrations → Slack).
- PagerDuty: `pagerduty-<service>` (must already be set up in
  Datadog UI → Integrations → PagerDuty).
- Email: `<team-dl@example.com>`.
- Microsoft Teams: `teams-<channel>` (if configured).

### Downtimes (optional)
Example: silence `env:prd` monitors weekdays 22:00–07:00 Asia/Kolkata.
Give me the scope expression and recurrence.

### Deliverable
Create ONLY these two files:
  products/<env>/<aws-region>/<env-tier>/<product>/backend.tfvars
  products/<env>/<aws-region>/<env-tier>/<product>/terraform.tfvars

In terraform.tfvars:
- enabled_modules = [ "notifications", <only modules needed> ]
- notification_targets = [ ... ]  (handles WITHOUT leading @; the
  notifications module adds @)
- Populate ONLY the alert maps for the enabled modules. No empty
  maps for disabled modules.
- For each map entry, set `scope_tags` to the exact Datadog tag keys
  that scope the alert to the team's resources (e.g.
  dbinstanceidentifier, queuename, kube_cluster_name).

HARD RULES:
- Do NOT invent metric names, tag keys, or notification handles.
- Before using any metric name you are not 100% sure of, fetch the
  Datadog integration page and cite the URL in a comment above the
  tfvars block.
- If a field is missing or ambiguous, STOP and ask me — do not guess.
- Do NOT modify anything under modules/ or the repo root.

Run `terraform fmt -recursive` on the two new files and report the paths.
```

---

## Summary

- **Part 1** goes in once per Claude session for Datadog work. The hard "verify-and-cite" rule means Claude cannot proceed without reading the Datadog docs for each resource and metric.
- **Part 2** has 8 tasks mirroring the Grafana build, but each task's prompt names the exact Datadog Terraform provider doc page + integration page Claude must fetch and cite before writing resources. If a metric or attribute isn't findable at those URLs, Claude is told to stop and ask.
- **Part 3** reuses the onboarding flow for new product workspaces.

Key differences from the Grafana prompts:

1. **No pinned metric list.** The Grafana prompts pinned PromQL verbatim; here Claude looks them up. This is by design — Datadog's metric names evolve per integration and we don't want to encode a snapshot that might be wrong when you run it.
2. **Different primitives.** Monitors (`datadog_monitor`), synthetics (`datadog_synthetics_test`), downtimes (`datadog_downtime_schedule`). No folders, no contact_point resource.
3. **Notification routing is inline.** `@slack-...`, `@pagerduty-...`, `@email` go directly in the monitor `message`. The notifications module just assembles the handle string.
4. **Shared messages come from Terraform outputs**, not a `datadog_message_template` resource (which doesn't exist).
5. **Two API keys** (`api_key` + `app_key`) stored in one Secrets Manager JSON, plus a region-specific `api_url`.

Every URL cited in Part 2 is one Claude must actually fetch; the citations end up as `# verified:` comments in the Terraform files for you to review before apply.
