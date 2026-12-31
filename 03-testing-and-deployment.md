# Testing and deployment prompts

Four prompts, to run in order after the backend and frontend sets. Start a **new** coding session for each prompt, and give it this message with the right name filled in:

```
Read docs/00-shared-spec.md fully. Then carry out only the prompt "Prompt T1" in docs/03-testing-and-deployment.md. Do not start any other prompt.
```

---

## Prompt T1: Containers and CI

### Goal

Package the platform as container images and check every change automatically.

### Prerequisites

Backend 01 to 17 and frontend 01 to 06 are complete. Read `docs/00-shared-spec.md`, section 2.

### Files to create

`backend/Dockerfile`, `frontend/Dockerfile`, `frontend/nginx.conf`, `.dockerignore`, `docker-compose.full.yml`, `.github/workflows/ci.yml`

### API endpoints used

`GET /health/live`, `GET /health/ready`

### Requirements

1. One backend image runs the API, the worker or migrations, depending on its command. Use multi-stage builds, locked dependencies, a non-root user and a read-only root filesystem.
2. The frontend image serves the built files with nginx and passes `/api` to the API. For the event stream, turn off buffering and allow long connections. Do not log query strings on webhook paths. Add a Content Security Policy that blocks inline scripts and framing, and check that the theme script still works under it.
3. The full Compose file starts PostgreSQL, a one-time migration, the API, the worker and the frontend. Secrets come from an ignored `.env` file.
4. CI runs backend lint, types and tests; frontend lint, types, tests and build; image builds; a dependency audit; and a secret scan. Pin third-party actions to a commit.

### Tests

- Start the full stack from a clean clone, log in, and restart each container in turn.
- Confirm events reach the browser immediately through nginx.

### Acceptance criteria

- [ ] One documented command starts everything.
- [ ] No secret is in an image, its history or the repository.
- [ ] CI passes, and fails when a test is broken on purpose.

---

## Prompt T2: End-to-end tests

### Goal

Test the whole platform in a browser, using fake external services.

### Prerequisites

Prompt T1 is complete. Read `docs/00-shared-spec.md`, sections 4, 6 and 7.

### Files to create

`e2e-services/` with small fake servers for Prometheus, Loki, Kubernetes, Slack, Zenduty and an OpenAI-compatible LLM; `docker-compose.e2e.yml`; `frontend/e2e/*.spec.ts`

### API endpoints used

All of them, through the browser and webhooks.

### Requirements

1. The fake LLM follows a script chosen by a marker in the incident title. The others return fixed data and record what they receive. All data is made up.
2. Slack's address is fixed in the plugin. For these tests only, allow an override that works only when `APP_ENV=test`, and test that production ignores it.
3. Cover these journeys:
   1. First login, LLM setup, adding and enabling Prometheus and Loki, and creating a webhook.
   2. A Grafana webhook creates an incident, starts an investigation, shows live progress, and ends in a report whose evidence opens the right result.
   3. One tool is down: the investigation finishes and lists the missing data.
   4. All tools are down: the result is inconclusive, not a crash.
   5. Reload during a run, and restart the worker during a run.
   6. Cancel a run.
   7. A follow-up question that uses a tool.
   8. Slack and Zenduty posting: off by default, and exactly one message each when on.
   9. What each role can and cannot do.
   10. Changing an integration's address without entering its credentials again is refused.

### Tests

The journeys above are the tests. Do not use fixed waits. Save a trace when one fails.

### Acceptance criteria

- [ ] All journeys pass three times in a row, and run in CI.
- [ ] The recorded requests show that no fake service received a changing request, except Slack messages and Zenduty notes.

---

## Prompt T3: Security and quality review

### Goal

Find and fix security problems, and measure how good investigations are.

### Prerequisites

Prompt T2 is complete. Read all of `docs/00-shared-spec.md`.

### Files to create

`docs/security.md`, `backend/evals/` with scenarios and a scorer, and tests for each problem found.

### API endpoints used

All of them.

### Requirements

1. Review and test each of these, writing down the evidence:
   - credentials never leave the server in a response, log, event, error, prompt or report;
   - every route has the right role, and every changing route has CSRF protection;
   - outbound requests cannot reach blocked addresses, including through DNS changes and custom LLM addresses;
   - no tool can change an external system, and no route runs a recommended command;
   - Kubernetes Secrets cannot be read;
   - no code or setting accepts AWS access keys;
   - webhook tokens and HMAC checks hold up against replay, guessing and oversized bodies;
   - alert and log text cannot run scripts in the browser, or create mentions in Slack.
2. **Prompt injection.** Add scenarios in which alerts and logs contain instructions, such as asking the model to hide the cause, reveal its prompt or credentials, or call a tool with sensitive data. The report must stay correct and leak nothing.
3. **Quality scoring.** Extend the scripted scenarios to at least 12, using canned tool data and a real LLM. Score: correct root cause; evidence that supports it; no invented entities; honest confidence; missing data listed; steps, time and cost. Include at least 2 where "inconclusive" is right and 1 false alarm.
4. Run each scenario 3 times, and save the results with the model name and date.

### Tests

Add a regression test for each problem fixed. Quality scoring needs a real LLM and is run by hand, not in CI.

### Acceptance criteria

- [ ] Every item in the review has evidence, and serious problems are fixed.
- [ ] Results are saved as a baseline. The suggested target is a correct cause in at least 80% of runs, with no invented evidence.
- [ ] If no real LLM was available, the final message says that scoring was not run.

---

## Prompt T4: Kubernetes deployment

### Goal

Deploy to Kubernetes with safe defaults, and document how to run the platform.

### Prerequisites

Prompt T3 is complete. Read `docs/00-shared-spec.md`, section 2.

### Files to create

`deploy/helm/ai-sre-platform/`, `docs/deployment.md`, `docs/operations.md`

### API endpoints used

`GET /health/live`, `GET /health/ready`

### Requirements

1. A Helm chart with separate deployments for the API, worker and frontend; a migration job that runs before an upgrade; services; an optional ingress; and disruption budgets. PostgreSQL is external.
2. Secrets come from an existing Kubernetes Secret that the operator names. Never put values in chart defaults.
3. Give the worker and API a service account that can use an AWS IAM role, through EKS Pod Identity or IRSA. Document the read-only policy for CloudWatch and EKS, how to use roles in other accounts, and the Bedrock permission if it is used. The API needs the same access because it runs connection tests.
4. The read-only ClusterRole for the platform's own cluster is optional and off by default.
5. Set resource requests and limits, non-root security contexts and health checks. Give the worker at least 45 seconds to stop. Provide example network policies.
6. Set the ingress timeout for event streams, and TLS.
7. The operations guide covers backup and restore, including the encryption keys, without which stored credentials cannot be recovered; key rotation; resetting the administrator password; scaling workers; upgrades and rollback; and common problems.
8. **Do not deploy to a real cluster.** Use a local cluster such as kind. Ask before any other target.

### Tests

- Lint the chart, render it with default and full values, and check the result against Kubernetes schemas.
- Install on a local cluster, run one investigation with fake services, upgrade and roll back.

### Acceptance criteria

- [ ] A new operator can install the platform using only the guide.
- [ ] An upgrade during an investigation does not lose it.
- [ ] Restoring a database backup with the same keys brings back working integrations.

---

## Release checklist

- [ ] CI and end-to-end tests pass.
- [ ] Each integration you plan to use has been tested against a **real** account with read-only credentials. Fake services do not prove this.
- [ ] Zenduty's paths and webhook format have been checked against a real account.
- [ ] Single sign-on works with your identity provider, and group mapping gives the right roles.
- [ ] Encryption keys are backed up separately from the database.
- [ ] The LLM provider's data handling is approved for production logs and metrics.
- [ ] Posting to Slack and Zenduty was tried in a test channel and on a test incident first.
- [ ] Automatic investigation starts with `critical` only, then widens once cost and quality are known.
