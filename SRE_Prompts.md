# DevOps Center — Rebuild Prompts

Built from the current code in `/Users/roshan.thirukumaran/Documents/yubi-devops-center` on `feat/temporal-mena-instance`, 2026-12-29.

## Choices baked into this guide
- **Scope:** all 10 subsystems, in order.
- **Runtime:** fresh Claude Code sessions per task.
- **Fidelity:** fix the known gaps while rebuilding (3-phase classifier, Redis-cached runbooks, X-Webhook-Secret auth from day one; drop `webhooks.py` stub, `post_flight_log_summarizer.py` dead code, empty `app/services/sre_checks/`, dormant Catalyst tables).
- **Integrations:** real wiring, env-var-driven. Fail loudly when creds missing.

## How to use
1. Create a brand-new empty repo on your laptop. `cd` into it.
2. Start Claude Code in that folder. Paste the **Master Prompt** below, verbatim, as your first message.
3. For each task in order, start a **new Claude Code session** in the same folder. Paste the Master Prompt first, then paste that task's prompt. Let Claude run to completion.
4. Run the task's **Test** before moving on. If it fails, iterate in the same session until green.
5. Commit after every green task. Branch per phase if you want cleaner history.

> **Faster workflow:** after Task 0.1 lands `CLAUDE.md` into the repo, Claude Code auto-loads it. You can skip pasting the Master Prompt and just paste the task prompt. But re-paste the master whenever you want a totally clean slate.

## Prerequisites on your side (one-time)
- macOS/Linux, Docker, Node 20+, Python 3.11+, Git, GitHub CLI.
- Access to: Kloudfuse (with API key), Zenduty API key + webhook secret, Grafana webhook secret, Yubi LLM proxy (or AWS Bedrock), ArgoCD/Jenkins credentials for later ops phases, Jira token, Slack webhook, GitHub PAT.
- Postgres and Redis you can run locally via docker-compose (scaffolded in Task 0.4).

---

# MASTER PROMPT

Copy everything between the `===` lines into a new Claude Code session as your first message. This is the rebuild's constant context.

```
===
You are helping me rebuild "DevOps Center" from scratch, in this working directory. It's an AI-powered incident investigation platform for SRE/DevOps teams at Yubi. Follow this document as the authoritative overview; the per-task prompt I paste after this will tell you which slice to build next.

## What the platform is
DevOps Center ingests alerts from Zenduty and Grafana, runs automated root cause analysis using LLM-driven agents against Kloudfuse observability data (metrics, logs, traces), and surfaces findings in a React dashboard with real-time SSE streaming and chat. Around that core sit nine more subsystems: DeepCheck/Post-Flight checks (automated health probes after deployments), Alert Audit (Terraform-declared Grafana alerts vs live Grafana), Runbook Library (versioned incident playbooks with approval + Git PR), Incident Tracker (manual incident records with RCA linkage), Deployment Tracker (release-aware marker webhook + post-flight fan-out), OnCall schedule mirror, LLM Cost tracking, Temporal Failure Bot (multi-cluster workflow failure monitor), and Chat/Agents (WebSocket chat over an investigation).

## Tech stack

### Backend
- Python 3.11+, FastAPI (async), SQLAlchemy 2.x async, Alembic for migrations
- pydantic + pydantic-settings for config
- Redis for cache, dynamic config, SSE replay, job state
- APScheduler for background jobs
- structlog for logging, OpenTelemetry optional
- pytest + pytest-asyncio (`asyncio_mode = auto`, `pythonpath = .`)
- ruff for lint + format
- httpx + aiohttp for external HTTP
- AsyncOpenAI for LLM proxy; boto3 for AWS Bedrock
- No AWS SDK for AWS resource metadata — manual CSV/JSON upload only

### Frontend
- React 18 + TypeScript, Vite, Tailwind CSS + CVA + `cn()` merge
- Radix UI primitives via shadcn-style `components/ui/`
- `@phosphor-icons/react` only — no lucide-react
- TanStack Query for server state, Zustand only for theme / truly-local state
- React Context for auth, other cross-cutting
- Axios via `services/api.ts`; native `EventSource` for SSE; `WebSocket` for chat
- react-router-dom

### Infra
- Postgres, Redis
- Docker + docker-compose (dev); Kubernetes (prod) via Kustomize (base + overlays/{dev,prd})
- ArgoCD ApplicationSets, Jenkins pipelines

### External integrations
- Kloudfuse (observability) — metrics, logs, traces, alerts, GraphQL
- Zenduty (alert source + REST ack) — webhook + REST client
- Grafana (alert source via webhook; managed alert rules for Alert Audit)
- Yubi LLM Proxy (OpenAI-compatible) OR AWS Bedrock Converse API
- Jira, Slack, GitHub (runbook PR), PagerDuty (via Zenduty)
- Temporal Cloud + MENA self-hosted Temporal (failure bot)

## Repository layout
```
backend/            FastAPI app, alembic, alert_auditor (vendored), sre_checks (vendored)
frontend/           React SPA
mcp-servers/        MCP integrations (start with kloudfuse/)
probe/              Go-based ephemeral K8s HAL-probe (for DeepCheck)
devops/             Dockerfiles, Jenkins, ArgoCD
k8s/                Kustomize base + overlays
scripts/            dev/prod helper shell scripts
docs/               design docs
```

## Core data flows

### Investigation pipeline
1. Ingress: `POST /api/v1/integrations/zenduty/webhook` (auto-sniffs Grafana) or `POST /api/v1/integrations/grafana/webhook`. Auth: `X-Webhook-Secret` header.
2. `InvestigationService.create_from_*_webhook` upserts incident, creates `Investigation` + alert event, tracks `AlertPattern`.
3. `AlertContextExtractor.extract(payload)` → `InvestigationTarget`.
4. `AlertCategorizer.classify(target)` — 3 phases:
   - Phase 1: Redis `runbook:keyword_index` built from `alert_keywords` on active runbooks.
   - Phase 2: `ALERT_CATEGORY_PATTERNS` regex dict (regression safety net — never modify in-place; grow Phase 1 to shrink it).
   - Phase 3: LLM classification with active runbook metadata (OTEL-wrapped, cost-attributed).
5. `runbook_service.get_investigation_context(category)` — Redis-first, DB fallback.
6. If severity ∈ `{critical, high}`: `start_investigation_run()` wires a ContextVar `CostAccumulator`, hands to `_execute_run()`.
7. Phase-1 SSE (`investigation_stream.py`): walks `collect[]` steps from the runbook, yields one event per step with the artifact.
8. Phase-2 agents: `orchestrator.run_full_investigation()` runs MetricsAgent + LogAnalysisAgent + KubernetesAgent + TraceAgent in parallel, then composes the 5-section RCA via LLM.
9. Persists `Finding` rows + `InvestigationMessage` (markdown RCA) + `InvestigationEvent` rows.
10. Zenduty incident auto-acknowledged on stream open (best-effort; failure becomes warning SSE event, not fatal).

### Post-Flight Checks pipeline
1. Webhook: `POST /api/v1/deployment-marker/webhook` from Jenkins/ArgoCD.
2. Resolve cluster via `clusters` table, rollback flag, recalc deployment aggregates.
3. APScheduler one-shot `DateTrigger` jobs stored in `pfc_scheduled_runs`: T+0 / T+15 / T+30.
4. Each trigger runs `deepcheck_executor.run_post_flight_checks()`.
5. Engine at `backend/sre_checks/` runs pod_status + grafana_metrics + kfuse_traces + kafka_health + log_analysis + temporal_health.
6. Non-LLM log check via `post_flight_logs.py` — Loki ERROR/WARN/INFO counts + Kfuse `getFpList` templates + three deep links. NO LLM summarizer (prior incident: $1.3K vs $50 budget blowout).
7. Results persisted in `post_flight_runs` with `release_tag`, `marker_id`, `deployment_id` FKs.
8. SSE stream to UI; Extended Monitoring burst slots scheduled on demand.

### Alert Audit pipeline
1. UI trigger or scheduled APScheduler job.
2. `GitSync` clones/pulls terraform repo (SHA-cached — skip if unchanged).
3. `MultifolderOrchestrator` fans `AuditPipeline` across folders in a `ThreadPoolExecutor`.
4. Per pipeline: `TerraformParser` → `GrafanaClient` (live rules) → `compare.compare_template_rule_to_tf` → `LiveChecker` → `HistoryAnalyzer` → `ThresholdAdvisor`.
5. Resolve product-scoped `template_overrides` via `policy_resolver.resolve_effective_policy`.
6. Persist `AlertAuditRun`; render HTML/CSV/XLSX; stream progress to UI.

## Hard rules (unconditional)
1. **5-section RCA.** Every investigation LLM response MUST include all five sections, in this order and with these exact headings: **RCA**, **Findings**, **Next Steps**, **SRE SOP compliance**, **Evidences and link**. Never rename, restructure, or omit. Validate the response shape before persisting; if any section is missing, fall back to `build_fallback_rca()`.
2. **Dual-track schema.** Every DB schema change lands in BOTH `backend/alembic/versions/` AND `backend/scripts/seed_data.py`. One without the other is a broken change.
3. **Alembic naming.** Migration filenames MUST include week/month/year: e.g. `add_alert_keywords_to_runbooks_w01_jan2027.py`.
4. **requirements.txt.** New Python deps → `backend/requirements.txt` or `mcp-servers/<name>/requirements.txt`. Never `pip install` without updating the file.
5. **File manifest for large changes.** If a change touches more than 2 files, list every file to be edited BEFORE starting and wait for my confirmation.
6. **AWS data manual only.** All AWS resource metadata (RDS, EKS, LB, Redis, Kafka) enters via CSV/JSON upload or UI form. Zero IAM keys. Zero `boto3` for AWS data sources (boto3 is allowed only for AWS Bedrock LLM calls).
7. **No SQLAlchemy string references.** `app/models/__init__.py` imports every model. Relationships use imported classes, never strings.
8. **Tests + lint before commit.** `pytest` green, `ruff check .` clean, `npm run lint` clean.
9. **Icons:** `@phosphor-icons/react` only, no `lucide-react`.
10. **Frontend HTTP:** all through `services/api.ts` (Axios + auth interceptor). SSE via native `EventSource`; WebSocket for chat.
11. **Server state in TanStack Query, not Zustand.** Zustand only for theme and truly client-local state.
12. **Sort investigations by `started_at`,** not `created_at` (matches Zenduty incident timing).
13. **Backend session pattern:** `async with get_db() as db:`. No manual `sys.path`, no PYTHONPATH tweaks; `pytest.ini` sets `pythonpath = .` and `asyncio_mode = auto`.

## Env vars (contract)
```
DATABASE_URL                 Postgres DSN
REDIS_URL                    Redis DSN (default redis://localhost:6379)
LLM_PROVIDER                 proxy | bedrock
LLM_PROXY_URL
LLM_PROXY_API_KEY
LLM_PROXY_MODEL
KLOUDFUSE_INSTANCES          JSON {"<kfuse_url>": "<api_key>"} — canonical multi-cluster source
KLOUDFUSE_API_URL            single-instance fallback
KLOUDFUSE_API_KEY            single-instance fallback
ZENDUTY_API_KEY
ZENDUTY_WEBHOOK_SECRET
GRAFANA_WEBHOOK_SECRET
ALERT_AUDIT_GIT_REPO_URL     Terraform repo URL
ALERT_AUDIT_GIT_PAT_TOKEN    Terraform repo auth
POST_FLIGHT_CHECKS_PATH      SRE automation tool root
TEMPORAL_CLUSTERS            JSON for temporal bot cluster registry; fallback = Cloud + MENA
TEMPORAL_API_KEY             Temporal Cloud bearer
OTEL_ENABLED                 default false
OTEL_SERVICE_NAME
DISPLAY_TIMEZONE             default Asia/Kolkata
JIRA_URL / JIRA_EMAIL / JIRA_API_TOKEN
SLACK_WEBHOOK_URL            temporal bot destination
GITHUB_TOKEN                 runbook approval → PR
OIDC_ISSUER / OIDC_CLIENT_ID / OIDC_CLIENT_SECRET / OIDC_REDIRECT_URI
FRONTEND_URL                 for CORS + OIDC redirects
CORS_ORIGINS                 JSON list
```

## Redis key namespaces
```
runbook:active:{category}                full investigation context blob incl. alert_keywords (no TTL, manual invalidation)
runbook:keyword_index                    hash keyword→category for Phase-1 classifier (no TTL, rebuilt on approve/set_active/delete/import)
llm_cache:{investigation_id}:{hash}      LLM response cache (TTL 300s)
devops_center:config:{key}               dynamic config overrides
aa:{job_id}:*                            alert audit SSE replay (TTL 1h)
pfc:cluster_region:{cluster_name}        PFC cluster→region (TTL 24h)
pfc:job:{job_id}                         PFC job state
pfc:queue:{deployment_id}                per-deployment PFC queue
```

## LLM layer
`get_llm()` returns `CachedLLM(LLMProxyLLM|BedrockLLM)`. Provider picked from `DynamicConfigManager` (Redis) with `Settings` fallback. All LLM calls wrapped in `async with _llm_span(operation, model):` from `app/core/otel.py`. Cost tracked via `ContextVar[CostAccumulator]` set at `start_investigation_run()`; flushed in bulk to `llm_cost_records`. Billing writes are WARNING-only — never fail an investigation on flush error.

## Real-time delivery
```
Investigation steps        SSE   POST /api/v1/agents/investigations/{id}/investigate-stream
Investigation runs         SSE   GET  /api/v1/agents/investigations/{id}/runs/{run_id}/stream
Post-flight checks         SSE   GET  /api/v1/deepcheck/post-flight/stream/{job_id}
Alert audit                SSE   GET  /api/v1/deepcheck/audit/stream/{job_id}
Chat                       WS    WS   /api/v1/agent-ws/{session_id}
```

## Design gaps we are fixing on this rebuild
- The 3-phase alert classifier is REAL in this rebuild (not aspirational). `alert_keywords` JSONB column on runbooks is first-class, Redis `runbook:keyword_index` warmed on boot and invalidated on mutation, regression safety net via `ALERT_CATEGORY_PATTERNS` code dict, LLM fallback with full cost attribution.
- `runbook_service` has Redis caching: `preload_active_runbooks()` on startup, invalidation on every `approve / set_active / delete / import_from_files`.
- There is NO `app/api/v1/webhooks.py` stub. All webhook ingress goes through `app/api/v1/integrations.py` with X-Webhook-Secret auth.
- `post_flight_log_summarizer.py` is NOT built. The non-LLM Kfuse fingerprint check is the sole log analysis in PFC.
- `app/services/sre_checks/` is never created. The engine lives only at `backend/sre_checks/`.
- Catalyst tables (`catalyst_tools`, `catalyst_requests`) are NOT added. If Catalyst is wanted later, it's a separate project.
- Zenduty webhook auth uses `X-Webhook-Secret` header from day one — no DevModeAuth fallback on webhooks.

## How to behave on each task
When I paste a per-task prompt after this master prompt, you will:
1. Confirm you've read this master prompt by stating, in one line, which hard rules apply to the task.
2. If more than 2 files need changes, list them and WAIT for me to confirm.
3. Follow the hard rules without exception.
4. After implementing, run the task's **Test** command yourself and show the output. If it fails, iterate.
5. Cite `file:line` in any report.
6. Never claim done without the test passing.
===
```

---

# TASK-BY-TASK PROMPTS

Each task is scoped to be completable in one Claude Code session (roughly 30–90 minutes, 1–15 files touched). The **Prompt** field is what you paste after the Master Prompt.

---

## Phase 0 — Bootstrap

### Task 0.1 — Repo skeleton
- **Goal:** Create the top-level folder layout, `.gitignore`, `README.md` stub, `CLAUDE.md`, and initialize git.
- **Prereqs:** None.
- **Prompt:**
  > Create the repo skeleton for DevOps Center in this directory.
  >
  > Create folders: `backend/`, `frontend/`, `mcp-servers/`, `probe/`, `devops/`, `k8s/`, `scripts/`, `docs/`.
  >
  > Create files:
  > - `.gitignore` (Python, Node, OS, IDE, `.env`, `.venv/`, `node_modules/`, `dist/`, `__pycache__/`, `*.pyc`, `.coverage`, `htmlcov/`)
  > - `README.md` — one-liner "DevOps Center — AI-powered incident investigation" + a pointer to `CLAUDE.md`
  > - `CLAUDE.md` — paste the exact Master Prompt you have, verbatim, so future Claude sessions in this folder auto-load it
  > - `.editorconfig` (UTF-8, LF, 2-space for JSON/YAML/MD, 4-space for Python)
  >
  > Run `git init` and `git add .` but do NOT commit — I'll review first.
- **Expected output:** Folders + files above. `git status` shows all files staged, nothing committed.
- **Test:** `ls -la` shows all folders. `cat CLAUDE.md | head -30` shows the Master Prompt opening. `git status` shows a clean staged tree.

### Task 0.2 — Backend scaffold
- **Goal:** Python venv, `requirements.txt`, ruff config, pytest config, minimal FastAPI app with `/health`.
- **Prereqs:** 0.1.
- **Prompt:**
  > Scaffold the backend.
  >
  > Create `backend/requirements.txt` with these pinned-major deps:
  > `fastapi`, `uvicorn[standard]`, `sqlalchemy>=2`, `asyncpg`, `alembic`, `pydantic>=2`, `pydantic-settings`, `redis>=5`, `apscheduler`, `structlog`, `httpx`, `aiohttp`, `python-jose[cryptography]`, `authlib`, `python-multipart`, `openai`, `boto3`, `opentelemetry-sdk`, `opentelemetry-exporter-otlp`.
  >
  > Create `backend/requirements-dev.txt`: `pytest`, `pytest-asyncio`, `pytest-mock`, `ruff`, `httpx` (for TestClient).
  >
  > Create `backend/pyproject.toml` with `[tool.ruff]` (line-length 100, target py311, select E/F/W/I/B/UP, ignore E501 in migrations).
  >
  > Create `backend/pytest.ini`:
  > ```
  > [pytest]
  > pythonpath = .
  > asyncio_mode = auto
  > ```
  >
  > Create `backend/app/__init__.py` (empty) and `backend/app/main.py` with a minimal FastAPI app that exposes `GET /health` returning `{"status": "ok"}`.
  >
  > Create `backend/app/api/__init__.py`, `backend/app/api/v1/__init__.py` with an empty `api_router = APIRouter()`, and wire it into `main.py` under prefix `/api/v1`.
  >
  > Create `backend/app/api/v1/health.py` with the healthcheck route.
  >
  > Do NOT create a venv — leave that to me.
- **Expected output:** All files above. `main.py` has lifespan placeholder, CORS middleware, router mount.
- **Test:**
  ```
  cd backend && python3 -m venv .venv
  .venv/bin/pip install -r requirements.txt -r requirements-dev.txt
  .venv/bin/uvicorn app.main:app --port 8000 &
  curl -s http://localhost:8000/api/v1/health
  ```
  Expect `{"status":"ok"}`. Kill the server.

### Task 0.3 — Settings + logging + .env template
- **Goal:** pydantic-settings `Settings` class, structlog config, `.env.example` with the full env contract.
- **Prereqs:** 0.2.
- **Prompt:**
  > Build backend config and logging.
  >
  > Create `backend/app/core/__init__.py`, `backend/app/core/config.py` with a `Settings(BaseSettings)` class covering EVERY env var from the Master Prompt's "Env vars (contract)" section. Use defaults where the master specifies them (e.g. `REDIS_URL = "redis://localhost:6379"`, `OTEL_ENABLED = False`, `DISPLAY_TIMEZONE = "Asia/Kolkata"`). `model_config = SettingsConfigDict(env_file=".env", extra="ignore")`.
  > Export `settings = Settings()` at module bottom.
  >
  > Create `backend/app/core/logging.py` with structlog JSON-renderer in prod, console-renderer in dev (switch on `LOG_PRETTY` env). Expose `configure_logging()`.
  >
  > Create `backend/app/core/timezone.py` with `utc_to_display_tz(dt)` and `format_datetime_ist(dt)` helpers honoring `settings.DISPLAY_TIMEZONE`.
  >
  > Call `configure_logging()` from `main.py` at module top.
  >
  > Create `backend/.env.example` mirroring the Env vars contract, every key present with a placeholder.
  >
  > Create `backend/.env` as a copy of `.env.example` (I'll fill in real values after).
- **Expected output:** Files above. `main.py` imports `configure_logging` and `settings`.
- **Test:** `.venv/bin/python -c "from app.core.config import settings; print(settings.REDIS_URL)"` prints the default. `.venv/bin/uvicorn app.main:app --port 8000 &` boots with structured log lines; `curl http://localhost:8000/api/v1/health` works. Kill.

### Task 0.4 — docker-compose for Postgres + Redis + scripts
- **Goal:** Local Postgres + Redis containers + run scripts.
- **Prereqs:** 0.1.
- **Prompt:**
  > Create `docker-compose.yml` at repo root with services:
  > - `postgres`: `postgres:16-alpine`, env `POSTGRES_USER=devops`, `POSTGRES_PASSWORD=devops`, `POSTGRES_DB=devops_center`, port `5432:5432`, named volume `pgdata`.
  > - `redis`: `redis:7-alpine`, port `6379:6379`, named volume `redisdata`.
  > Both with `restart: unless-stopped` and healthchecks.
  >
  > Create `scripts/run-postgres.sh`, `scripts/run-redis.sh`, `scripts/run-all.sh`, `scripts/stop-all.sh`. Each `chmod +x`. `run-all.sh` runs `docker compose up -d postgres redis`.
  >
  > Create `scripts/run-backend.sh` — runs `cd backend && .venv/bin/uvicorn app.main:app --reload --port 8000`.
  >
  > Append `DATABASE_URL=postgresql+asyncpg://devops:devops@localhost:5432/devops_center` to `backend/.env` and `.env.example`.
- **Expected output:** Compose file + 5 shell scripts.
- **Test:** `./scripts/run-all.sh && docker ps | grep -E "postgres|redis"` shows both running. `./scripts/stop-all.sh` tears them down.

### Task 0.5 — Database wiring
- **Goal:** Async engine, `get_db`, `init_db`, `close_db`.
- **Prereqs:** 0.3, 0.4.
- **Prompt:**
  > Build backend DB wiring in `backend/app/core/database.py`.
  >
  > - Async SQLAlchemy engine from `settings.DATABASE_URL` (must be `postgresql+asyncpg`).
  > - `async_session_factory = async_sessionmaker(engine, expire_on_commit=False)`.
  > - `async def get_db() -> AsyncIterator[AsyncSession]:` — FastAPI dep-shaped yield session with commit/rollback-on-exit semantics.
  > - `@asynccontextmanager async def get_db_context():` for non-dep callers.
  > - `async def init_db():` — creates `Base.metadata` tables ONLY when `settings.ENV in {"dev", "test"}`; in prod this is a no-op (Alembic owns the schema).
  > - `async def close_db():` — disposes the engine.
  > - `Base = declarative_base()` exported.
  >
  > Call `await init_db()` in the FastAPI lifespan on startup, `await close_db()` on shutdown.
  >
  > Add `ENV` field to `Settings` (default `"dev"`).
- **Expected output:** `database.py` + `main.py` lifespan updated.
- **Test:** `./scripts/run-all.sh`, start backend, `curl /api/v1/health` works, logs show the engine connecting. Kill.

---

## Phase 1 — Core infra

### Task 1.1 — Alembic + Tenant + User
- **Goal:** Alembic init, first migration with `tenants` + `users`.
- **Prereqs:** 0.5.
- **Prompt:**
  > Initialize Alembic in `backend/alembic/`. Configure `alembic.ini` + `env.py` to use the async engine from `app.core.database` and to import models from `app.models`.
  >
  > Create `backend/app/models/__init__.py` (imports every model explicitly — hard rule 7).
  >
  > Create `backend/app/models/tenant.py` with `Tenant(id PGUUID, name str, slug str unique, created_at)`.
  >
  > Create `backend/app/models/user.py` with `User(id PGUUID, tenant_id FK → tenants, email str unique, name str, role str enum('Viewer','Developer','SRE','SRE_Admin'), created_at)`.
  >
  > Import both in `models/__init__.py`.
  >
  > Generate first migration: `.venv/bin/alembic revision --autogenerate -m "initial_schema_w01_jan2027"`. Verify filename matches the w/month/year convention; rename if autogen drops it.
  >
  > Create `backend/scripts/seed_data.py` that opens a session, inserts one tenant `yubi` + one user `roshan.thirukumaran@go-yubi.com` with role `SRE_Admin`. Idempotent (`INSERT ... ON CONFLICT DO NOTHING`).
- **Expected output:** `alembic/` tree + 2 model files + migration + seed_data.py.
- **Test:** `.venv/bin/alembic upgrade head` — migration applies clean. `.venv/bin/python scripts/seed_data.py` — seeds silently. Rerun seed — still silent (idempotent).

### Task 1.2 — Auth
- **Goal:** OIDC login + callback + session cookie, `CurrentUser` / `AdminUser` deps.
- **Prereqs:** 1.1.
- **Prompt:**
  > Build auth under `backend/app/auth/`.
  >
  > Files:
  > - `app/auth/__init__.py`
  > - `app/auth/oidc.py` — Authlib `OAuth` client configured from `settings.OIDC_*`.
  > - `app/auth/router.py` — `router = APIRouter(prefix="/auth")` with `GET /login` (redirect to OIDC), `GET /callback` (code exchange → upsert User by email → set signed session cookie `dc_session`), `POST /logout` (clear cookie), `GET /me` (returns current user).
  > - `app/auth/dependencies.py` — `CurrentUser`, `AdminUser` (requires role `SRE_Admin`), `DbSession = Annotated[AsyncSession, Depends(get_db)]`.
  > - `app/api/deps.py` re-exports `CurrentUser`, `AdminUser`, `DbSession`.
  >
  > Session cookie: HTTP-only, SameSite=Lax, secure in prod, signed with `settings.SESSION_SECRET` (add to Settings).
  >
  > Mount auth router at root in `main.py` (not under `/api/v1`).
  >
  > Add a stub `require_role(min_role)` helper that `hasMinRole` on the frontend will mirror.
  >
  > NO DevModeAuth. If OIDC env vars missing, server fails to start with a clear error.
  >
  > File manifest: 5 new files + edits to `main.py` + `config.py`. That's more than 2 — list them and wait for my confirmation before writing.
- **Expected output:** Auth tree + router mount + Settings additions.
- **Test:** With dummy OIDC env, server starts. `curl http://localhost:8000/auth/login` returns 302 to IdP.

### Task 1.3 — Redis + cache
- **Goal:** `get_redis`, `close_redis`, `cache` module, `DynamicConfigManager`.
- **Prereqs:** 0.4, 0.5.
- **Prompt:**
  > Build `backend/app/core/redis.py` with:
  > - Module-level `_redis: Redis | None`
  > - `async def get_redis() -> Redis` — lazy init from `settings.REDIS_URL`, async client.
  > - `async def close_redis()`.
  >
  > Build `backend/app/core/cache.py` with:
  > - `async def cache_get(key: str) -> str | None`
  > - `async def cache_set(key: str, value: str, ttl: int | None = None)`
  > - `async def cache_del(key: str)`
  > - `def cache_key(*parts: str) -> str` — colon-join.
  >
  > Build `backend/app/core/dynamic_config.py`:
  > - `class DynamicConfigManager` with `__init__(self, redis, defaults)`.
  > - `async def get(key) -> str`, `async def set(key, value)`, `async def all() -> dict`.
  > - Reads from `devops_center:config:{key}` namespace.
  > - Falls back to `defaults` (the Settings snapshot).
  > - Module-level `dynamic_config: DynamicConfigManager | None = None` set at startup in lifespan.
  >
  > In `main.py` lifespan:
  > - Open redis; attach to `app.state.redis`.
  > - Seed defaults via `SET NX` for: `llm_provider`, `llm_proxy_url`, `llm_proxy_model`, `otel_enabled`, `otel_service_name`.
  > - Build `DynamicConfigManager(redis, defaults=...)` and set module-level `dynamic_config`.
  >
  > Shutdown: `close_redis()`.
- **Expected output:** 3 new core modules + lifespan wiring.
- **Test:** Start backend, `redis-cli --scan --pattern "devops_center:config:*"` lists the seeded keys.

### Task 1.4 — APScheduler
- **Goal:** `start_scheduler`, `stop_scheduler`, empty job registry.
- **Prereqs:** 1.3.
- **Prompt:**
  > Create `backend/app/core/scheduler.py`.
  > - `scheduler = AsyncIOScheduler()`
  > - `def start_scheduler()` — adds no jobs yet (future phases register their own); just starts the scheduler.
  > - `def stop_scheduler()` — shutdown with `wait=False`.
  > - Export `scheduler` module-level.
  >
  > Wire `start_scheduler()` at end of lifespan startup, `stop_scheduler()` at start of lifespan shutdown.
- **Expected output:** Scheduler module + lifespan hooks.
- **Test:** Start backend, logs show "Scheduler started". Shutdown clean.

### Task 1.5 — OTEL skeleton
- **Goal:** `init_otel_from_settings`, `_llm_span` context manager stub.
- **Prereqs:** 1.3.
- **Prompt:**
  > Create `backend/app/core/otel.py`.
  >
  > - `def init_otel_from_settings()` — if `settings.OTEL_ENABLED` is true (also read live from `dynamic_config`), configure OTLP exporter with `OTEL_SERVICE_NAME`. If false, no-op.
  > - `def _otel_active() -> bool` — reads Redis dynamic config on each call so the toggle works without restart.
  > - `@asynccontextmanager async def _llm_span(operation: str, model: str, provider: str = "proxy")` — if active, create span `llm.{operation}` with attributes `llm.model`, `llm.provider`; else no-op yield.
  > - `def _set_usage_attributes(span, usage)` helper.
  >
  > Call `init_otel_from_settings()` in lifespan after Redis init.
- **Expected output:** OTEL module + lifespan call.
- **Test:** Boot with `OTEL_ENABLED=false` — no OTLP traffic. Flip env, restart, logs mention the exporter.

---

## Phase 2 — LLM layer

### Task 2.1 — BaseLLM + dataclasses
- **Goal:** Provider interface + typed message/response structs.
- **Prereqs:** 1.5.
- **Prompt:**
  > Create `backend/app/core/llm.py` with ONLY the base types in this task:
  > - `@dataclass class Message` (`role`: Literal["system","user","assistant"], `content`: str, optional `name`, `tool_call_id`).
  > - `@dataclass class LLMResponse` (`content`: str, `model`: str, `provider`: str, `input_tokens`: int, `output_tokens`: int, `cached`: bool = False, `raw`: dict | None = None).
  > - `@dataclass class LLMStreamChunk` (`delta`: str, `finished`: bool, `usage`: dict | None).
  > - `class BaseLLM(ABC)` with abstract `async def generate(messages, model=None, max_tokens=None, temperature=0.0, **kwargs) -> LLMResponse` and `async def generate_stream(...) -> AsyncIterator[LLMStreamChunk]`.
  >
  > No providers yet.
- **Expected output:** Single `llm.py` module.
- **Test:** `.venv/bin/python -c "from app.core.llm import BaseLLM, Message, LLMResponse; print('ok')"`.

### Task 2.2 — LLMProxyLLM
- **Goal:** AsyncOpenAI-backed provider against the Yubi LLM proxy.
- **Prereqs:** 2.1, 1.5.
- **Prompt:**
  > In `app/core/llm.py`, add `class LLMProxyLLM(BaseLLM)`.
  > - Constructor accepts `base_url`, `api_key`, `default_model`.
  > - Uses `openai.AsyncOpenAI(base_url=f"{base_url}/v1", api_key=api_key)`.
  > - `generate()` wraps the call in `_llm_span("generate", model, "proxy")`; converts `Message` list to OpenAI format; returns `LLMResponse` with token counts from `usage`.
  > - `generate_stream()` does the same with streaming.
  > - Guard against deep call stacks: if `sys.getrecursionlimit() - sys._getframe().f_depth < 100`, offload the OpenAI call via `asyncio.create_task(...)` and await it.
- **Expected output:** Updated `llm.py`.
- **Test:** `.venv/bin/python -c "import asyncio; from app.core.llm import LLMProxyLLM, Message; print(asyncio.run(LLMProxyLLM('<YOUR_PROXY>', '<KEY>', 'claude-sonnet-4-5').generate([Message('user', 'ping')])).content)"` with your real proxy.

### Task 2.3 — BedrockLLM
- **Goal:** AWS Bedrock Converse backend.
- **Prereqs:** 2.1.
- **Prompt:**
  > In `app/core/llm.py`, add `class BedrockLLM(BaseLLM)` using `boto3.client("bedrock-runtime")`. Supports `aws_bearer_token_bedrock` env (preferred) or standard AWS key/secret from env. Uses the Converse API. OTEL-wrapped like the proxy. Streaming uses Converse's streaming response.
- **Expected output:** `llm.py` updated.
- **Test:** Only if you have Bedrock creds: smoke-test the same way as 2.2 with `claude-sonnet-4-5-20250101-v2:0` or similar. Otherwise skip — unit tests will cover via mock.

### Task 2.4 — CachedLLM
- **Goal:** Redis-backed response cache wrapping any provider.
- **Prereqs:** 2.2, 1.3.
- **Prompt:**
  > Create `backend/app/core/llm_cache.py`.
  > - `class CachedLLM` wraps any `BaseLLM`. Uses `__getattr__` delegation (not inheritance — avoids circular imports with `BaseLLM` subclassing patterns).
  > - Cache key: `f"llm_cache:{investigation_id or 'global'}:{sha256(json.dumps(messages) + system_prompt + str(max_tokens) + str(temperature)).hexdigest()[:32]}"`.
  > - TTL 300s. Streaming `generate_stream()` is pass-through — no caching.
  > - `generate()` checks Redis first; on hit returns `LLMResponse(..., cached=True)`; on miss calls inner, stores, returns.
  > - Reads `investigation_id` from a module-level `ContextVar[str | None]` named `current_investigation_id`.
  > - `async def flush_llm_cache(investigation_id: str | None = None)` — admin helper, `SCAN + DEL` matching prefix.
  >
  > In `app/core/llm.py`, add `def get_llm(provider: str | None = None) -> CachedLLM`. Resolve provider from `dynamic_config.get("llm_provider")` with `settings.LLM_PROVIDER` fallback. Returns `CachedLLM(LLMProxyLLM(...))` or `CachedLLM(BedrockLLM(...))`.
- **Expected output:** `llm_cache.py` + `get_llm()` in `llm.py`.
- **Test:** Boot backend. In Python REPL, call `get_llm().generate([Message('user', 'ping')])` twice; second call returns `cached=True`.

### Task 2.5 — Pricing registry + table
- **Goal:** `llm_model_pricing` table, pricing lookup.
- **Prereqs:** 1.1, 2.1.
- **Prompt:**
  > Create `backend/app/models/llm_model_pricing.py` — table `llm_model_pricing` with `(id PK, model VARCHAR unique, alias VARCHAR, provider VARCHAR, input_price_per_mtok NUMERIC(12,6), output_price_per_mtok NUMERIC(12,6), cached_input_price_per_mtok NUMERIC(12,6) nullable, updated_at)`. Unique on `(model)`.
  >
  > Import in `models/__init__.py`.
  >
  > Create `backend/app/core/pricing_registry.py`:
  > - `normalize_model_key(model: str) -> str` — lowercase + strip region prefixes like `us.` and stable-anchor-id tails.
  > - `@dataclass class ModelPrice` (input, output, cached_input | None).
  > - `@dataclass class ModelEntry` (model, alias, provider, price: ModelPrice).
  > - `@dataclass class CatalogSnapshot(entries: dict[str, ModelEntry])`.
  > - `_snapshot: CatalogSnapshot | None` module-level; `def current_snapshot() -> CatalogSnapshot | None`.
  > - `async def load_from_db(source_url: str = "")` — reads all `llm_model_pricing` rows, builds snapshot.
  > - `def lookup(model: str) -> ModelPrice | None` — normalizes + hits snapshot.
  > - `def lookup_provider(model: str) -> str | None`.
  > - `def build_snapshot(entries: list[dict]) -> CatalogSnapshot` — pure helper for the Foundry refresher.
  >
  > Generate migration `add_llm_model_pricing_w01_jan2027.py`. Reflect in `seed_data.py` with no rows (empty table OK).
  >
  > Call `await load_from_db()` in lifespan startup after DB init.
- **Expected output:** 1 model + 1 registry + migration + seed_data update + lifespan hook.
- **Test:** Migration applies clean. `.venv/bin/python -c "from app.core.pricing_registry import lookup; print(lookup('claude-sonnet-4-5'))"` returns `None` (empty table).

### Task 2.6 — Cost accumulator + table
- **Goal:** ContextVar accumulator, `llm_cost_records` table, bulk flush.
- **Prereqs:** 2.5.
- **Prompt:**
  > Create `backend/app/models/llm_cost.py` — table `llm_cost_records`: `(id PK, tenant_id FK, investigation_id FK nullable, run_id FK nullable, call_site VARCHAR, model VARCHAR, provider VARCHAR, input_tokens INT, output_tokens INT, cost_usd NUMERIC(14,8), cached BOOL, pricing_missing BOOL default FALSE, created_at)`. Indexes on `(tenant_id, created_at DESC)` and `(created_at DESC)`.
  >
  > Create `backend/app/core/llm_pricing.py`:
  > - `def compute_cost(input_tokens, output_tokens, model, cached=False) -> Decimal`.
  > - `def provider_for_model(model) -> str` — thin wrapper over `pricing_registry.lookup_provider`.
  >
  > Create `backend/app/core/cost_accumulator.py`:
  > - `@dataclass class CostRecord` (all columns of `llm_cost_records` minus id/created_at).
  > - `class CostAccumulator`: in-memory list + cursor. `record(call)` appends. `pending()` returns not-yet-flushed. `async flush_pending(db)` bulk inserts past cursor. `async flush_totals(db, run_id)` SUMs locally + updates `investigation_runs.total_cost_usd/input_tokens/output_tokens` for that run; commits. All flush methods are try/except WARNING — never propagate.
  > - `ContextVar[CostAccumulator | None]` `current_accumulator`.
  > - `@asynccontextmanager async def CostContext(investigation_id, run_id, tenant_id)` — sets the ContextVar, yields the accumulator. `asyncio.create_task(...)` inherits via contextvars copy.
  > - Thresholds `FLUSH_EVERY_N = 25`, `FLUSH_EVERY_SECONDS = 30`. `record()` triggers `flush_pending` if either exceeded.
  >
  > Patch `LLMProxyLLM.generate` and `BedrockLLM.generate` to call `current_accumulator.get().record(CostRecord(...))` after a successful call. `CachedLLM.generate` records a `cached=True` row with `cost_usd=0`.
  >
  > Generate migration `add_llm_cost_records_w01_jan2027.py`. Reflect in `seed_data.py`.
- **Expected output:** 1 model + 2 core modules + migration + seed update + provider patches.
- **Test:** Migration clean. Fake an investigation via REPL: wrap a `CostContext(...)` around a `get_llm().generate(...)` call; after context exits, `SELECT * FROM llm_cost_records;` shows 1 row.

### Task 2.7 — Cost API
- **Goal:** `/cost/*` routes + pricing resolve.
- **Prereqs:** 2.6.
- **Prompt:**
  > Create `backend/app/api/v1/cost.py` with `router = APIRouter(tags=["cost"])` (no prefix).
  > Endpoints:
  > - `GET /investigations/{id}/cost` — all `llm_cost_records` for the investigation, grouped by `(model, call_site)`.
  > - `GET /cost/summary?from=&to=&group_by=tenant|model|product` — rollup.
  > - `GET /cost/pricing` — snapshot dump from `pricing_registry.current_snapshot()`.
  > - `GET /cost/pricing/resolve?model=...` — returns normalized key + `ModelPrice` or 404.
  >
  > Mount in `app/api/v1/__init__.py` under the api_router (no prefix inside the router).
- **Expected output:** `cost.py` + router mount.
- **Test:** `curl http://localhost:8000/api/v1/cost/pricing` returns empty list; `curl /api/v1/cost/pricing/resolve?model=claude-sonnet-4-5` returns 404.

---

## Phase 3 — Runbooks (with Redis cache)

### Task 3.1 — Runbooks table
- **Goal:** `runbooks` table with `alert_keywords` first-class.
- **Prereqs:** 1.1.
- **Prompt:**
  > Create `backend/app/models/runbook.py`:
  > Columns: `id PGUUID PK, title str, category str (unique when is_active=true — enforce via partial index), status VARCHAR enum('draft','pending_approval','approved','approved_with_pending','deprecated') default 'draft', is_active bool default false, body TEXT (markdown), collect JSONB (list of step names), triage TEXT, alert_keywords JSONB (list of strings for Phase-1 classifier), pending_changes JSONB default '{}', last_pr_url VARCHAR nullable, last_approved_by VARCHAR nullable, last_approved_at timestamptz nullable, created_at, updated_at`.
  >
  > Partial unique index: `CREATE UNIQUE INDEX uq_runbooks_active_per_category ON runbooks(category) WHERE is_active`.
  >
  > GIN index on `alert_keywords`.
  >
  > Import in `models/__init__.py`.
  >
  > Generate migration `add_runbooks_w01_jan2027.py`. Reflect in `seed_data.py` with no rows yet.
- **Expected output:** 1 model + migration + seed update.
- **Test:** Migration clean. `psql ... -c "\d runbooks"` shows the schema.

### Task 3.2 — RunbookService DB layer
- **Goal:** CRUD + pending-changes workflow.
- **Prereqs:** 3.1.
- **Prompt:**
  > Create `backend/app/services/runbook_service.py`.
  > Methods (all async, take `db: AsyncSession` first):
  > - `get(db, runbook_id) -> Runbook | None`
  > - `get_by_category(db, category) -> Runbook | None` (the active one, `status IN ('approved','approved_with_pending')`)
  > - `list_all(db, status=None, category=None)`
  > - `create(db, data) -> Runbook` (status=draft)
  > - `update(db, rid, updates, user) -> Runbook` — role-gated. Any user: appends to `pending_changes` JSONB, bumps status to `pending_approval` (or `approved_with_pending` if currently approved); SRE+: can set `alert_keywords` directly; SRE_Admin: can modify live columns.
  > - `delete(db, rid, user)` — SRE_Admin only. If deleting active, auto-promote most recently approved peer.
  >
  > NO Redis in this file — Task 3.3 adds the cache layer on top.
- **Expected output:** Service file.
- **Test:** `.venv/bin/pytest backend/tests/test_runbook_service.py` — stub a passing `test_create_runbook` test to validate the module imports and DB interactions.

### Task 3.3 — Runbook Redis cache
- **Goal:** `preload_active_runbooks`, `get_investigation_context`, invalidation hooks.
- **Prereqs:** 3.2, 1.3.
- **Prompt:**
  > Extend `app/services/runbook_service.py`:
  > - `_RUNBOOK_CACHE_KEY = lambda cat: f"runbook:active:{cat}"`
  > - `_KEYWORD_INDEX_KEY = "runbook:keyword_index"`
  > - `_DEFAULT_COLLECT = ["cpu_metrics", "memory_metrics", "k8s_events", "error_logs"]`
  >
  > Methods to add:
  > - `async def get_investigation_context(db, category)` — tries Redis first (JSON blob with `collect`, `triage`, `runbook` body, `runbook_title`, `alert_keywords`); on miss, hits DB via `get_by_category`, serializes, writes to Redis with NO TTL, returns. On no active runbook, returns `{collect: _DEFAULT_COLLECT, runbook: None}`.
  > - `async def preload_active_runbooks(db)` — called at startup. `SELECT * FROM runbooks WHERE is_active`. For each: write `runbook:active:{category}` and build `runbook:keyword_index` as a Redis HASH `{keyword: category}` (lowercase keywords).
  > - `async def _invalidate(category)` — DEL `runbook:active:{category}`; rebuild `runbook:keyword_index` from scratch (SELECT across all active).
  > - `async def approve(db, rid, approver, target_branch)` — merges `pending_changes` into live columns, sets `status='approved'`, calls `_invalidate(category)`, then fire-and-forget `runbook_git_service.create_pr_for_runbook(...)` (we build that in 3.6).
  > - `async def reject(db, rid)` — clears `pending_changes`, status reverts.
  > - `async def set_active(db, rid)` — atomically `UPDATE runbooks SET is_active=false WHERE category=X AND id<>Y` then flip target. Reject unless status is approved/approved_with_pending. Invalidate.
  > - `async def delete(db, rid)` — if active, auto-promote peer, then invalidate.
  > - `async def import_from_files(db, overwrite=False)` — reads `backend/runbooks/*.md`, parses frontmatter, upserts; invalidates all touched categories.
  >
  > Add `await runbook_service.preload_active_runbooks(db)` to lifespan startup after DB init.
- **Expected output:** Updated service + lifespan hook.
- **Test:** Seed a runbook via REPL (`is_active=true, alert_keywords=['cpu_high']`). Restart backend. `redis-cli HGETALL runbook:keyword_index` shows `cpu_high -> <category>`. `redis-cli GET runbook:active:<category>` shows the JSON blob.

### Task 3.4 — Runbook routes
- **Goal:** `/api/v1/runbooks` CRUD + approval + keywords.
- **Prereqs:** 3.3.
- **Prompt:**
  > Create `backend/app/api/v1/runbooks.py` with `router = APIRouter(prefix="/runbooks", tags=["runbooks"])`.
  > Endpoints:
  > - `GET /` — list_all (filters `status`, `category`, `tag`).
  > - `POST /` — create (any user).
  > - `GET /{id}` — get.
  > - `PATCH /{id}` — update (role-gated per service).
  > - `DELETE /{id}` — AdminUser only.
  > - `POST /{id}/approve` — AdminUser only. Body `{approved_by, target_branch}`.
  > - `POST /{id}/reject` — AdminUser only.
  > - `POST /{id}/set-active` — AdminUser only.
  > - `POST /{id}/reload` — AdminUser only; re-runs `import_from_files` with overwrite.
  > - `GET /{id}/alert-keywords` — list.
  > - `POST /{id}/alert-keywords` — add (SRE+).
  > - `DELETE /{id}/alert-keywords/{kw}` — remove (SRE+).
  >
  > Mount in `api/v1/__init__.py`.
  >
  > File manifest will include routes + schemas + mount. Keep schemas in `app/schemas/runbook.py`. That's 3 files + 1 edit — list them and WAIT for confirmation.
- **Expected output:** Router + schemas + mount.
- **Test:** `curl -X GET http://localhost:8000/api/v1/runbooks/` with session cookie returns `[]`.

### Task 3.5 — Runbook git PR integration
- **Goal:** Approval creates a GitHub PR with the merged body.
- **Prereqs:** 3.3.
- **Prompt:**
  > Create `backend/app/services/runbook_git_service.py`.
  > - `async def create_pr_for_runbook(runbook: Runbook, approver: str, target_branch: str) -> str | None`
  > - Uses `GITHUB_TOKEN` + `RUNBOOK_GIT_REPO` (add to Settings) + `RUNBOOK_GIT_PATH` (default `backend/runbooks/`).
  > - Clones a shallow mirror into TMPDIR, creates branch `runbook/<slug>-<timestamp>`, writes the markdown file, commits, pushes, opens PR via `gh` CLI subprocess or GitHub REST API.
  > - Returns PR URL. On any failure: log WARNING, return None (NEVER raise — approval must still succeed).
  >
  > Update `runbook_service.approve()` to call this fire-and-forget (`asyncio.create_task`) and on success write `runbook.last_pr_url`.
- **Expected output:** Service + approve() hook.
- **Test:** With `GITHUB_TOKEN` + a scratch repo set, approve a runbook; PR shows in GitHub. Without creds, approval still succeeds; log line shows the failure.

---

## Phase 4 — Alert pipeline (3-phase classifier)

### Task 4.1 — Alert + Investigation models
- **Goal:** All core tables for the investigation flow.
- **Prereqs:** 3.1.
- **Prompt:**
  > Create models (one file each under `backend/app/models/`), import all in `__init__.py`:
  > - `webhook_event.py` — `WebhookEvent(id, source VARCHAR, received_at, payload JSONB, headers JSONB, processed_at nullable)`.
  > - `alert_pattern.py` — `AlertPattern(id, alert_title_hash str, detected_category str, expected_category str nullable, kfuse_base_url str nullable, label_keys JSONB, occurrence_count int, first_seen, last_seen, needs_review bool)`.
  > - `cluster.py` — `Cluster(id, name unique, cluster_endpoint unique, display_name, environment, created_at)`.
  > - `investigation.py` — contains four models in one file:
  >   - `Investigation(id PGUUID, tenant_id FK, alert_name str, alert_category str, severity str, status str enum('active','acknowledged','resolved','archived'), started_at timestamptz, alert_triggered_at timestamptz nullable, zenduty_incident_id str nullable unique, grafana_fingerprint str nullable unique, team str nullable, assigned_to str nullable, extra_data JSONB, created_at, updated_at)`. Index on `(tenant_id, started_at DESC)`.
  >   - `InvestigationEvent(id, investigation_id FK CASCADE, kind str, payload JSONB, created_at)`.
  >   - `InvestigationMessage(id, investigation_id FK CASCADE, role str enum('user','assistant','system'), content TEXT, created_at)`.
  >   - `Finding(id, investigation_id FK CASCADE, finding_type str, title str, description TEXT, severity str, evidence JSONB, recommendations JSONB, created_at)`.
  >   - `InvestigationRun(id, investigation_id FK CASCADE, status str enum('pending','running','completed','failed'), triggered_by str, started_at, finished_at nullable, total_cost_usd NUMERIC(14,8) default 0, total_input_tokens int default 0, total_output_tokens int default 0, result_message_id FK nullable, error_message TEXT nullable)`.
  >
  > Generate ONE migration `add_core_investigation_tables_w02_jan2027.py` with all 4 files' tables.
  > Reflect every table in `seed_data.py`.
  >
  > File manifest = 4 new model files + __init__.py edit + migration + seed_data edit. That's 7 edits. List them and wait.
- **Expected output:** 4 model files + migration + seed update.
- **Test:** Migration clean. `psql -c "\dt"` lists `webhook_events`, `alert_patterns`, `clusters`, `investigations`, `investigation_events`, `investigation_messages`, `findings`, `investigation_runs`.

### Task 4.2 — AlertContext extractor
- **Goal:** Parse Zenduty + Grafana payloads into `InvestigationTarget`.
- **Prereqs:** 4.1.
- **Prompt:**
  > Create `backend/app/services/alert_context.py`.
  >
  > - `@dataclass class InvestigationTarget`: `alert_name`, `alert_category`, `severity`, `service`, `namespace`, `cluster`, `pod_pattern`, `labels: dict`, `kfuse_base_url`, `trace_id`, `lender_api_name`, `started_at`, `extra_data: dict`.
  > - `class AlertContextExtractor`:
  >   - `def extract(payload: dict, source: Literal['zenduty', 'grafana']) -> InvestigationTarget`.
  >   - `def extract_from_extra_data(extra: dict) -> dict` — pulls service/namespace/cluster/labels.
  >   - `def extract_from_incident_title(title: str) -> dict` — regex-based.
  > - Module-level `alert_context_extractor = AlertContextExtractor()`.
  >
  > Do NOT include categorization here — leave `alert_category` empty; Task 4.4 will fill it.
- **Expected output:** `alert_context.py`.
- **Test:** `pytest backend/tests/test_alert_context.py` with a Zenduty-payload fixture and a Grafana-payload fixture, each expecting the correct `InvestigationTarget` shape.

### Task 4.3 — Pattern regex dict (Phase 2)
- **Goal:** `ALERT_CATEGORY_PATTERNS` safety net.
- **Prereqs:** 4.2.
- **Prompt:**
  > Create `backend/app/services/alert_patterns_dict.py`.
  > Export `ALERT_CATEGORY_PATTERNS: dict[str, list[re.Pattern]]` covering the main categories: `cpu_high`, `memory_high`, `pod_crash`, `pod_restart`, `pod_pending`, `http_5xx`, `http_latency`, `http_error_rate`, `trace_latency`, `kafka_consumer_lag`, `kafka_broker_down`, `temporal_workflow_failure`, `db_connection_pool`, `db_replication_lag`, `redis_memory`, `disk_full`, `node_notready`, `istio_5xx`, `cert_expiry`.
  > Each value is a list of `re.compile(...)` patterns that will match common alert names at Yubi.
  >
  > Module docstring: "Regression safety net — do NOT mutate in place. Grow Phase-1 keywords instead."
- **Expected output:** Single module.
- **Test:** `pytest backend/tests/test_alert_patterns_dict.py` — asserts at least 15 categories, every value is `list[re.Pattern]`.

### Task 4.4 — AlertCategorizer (3-phase)
- **Goal:** The actual classifier.
- **Prereqs:** 4.3, 3.3.
- **Prompt:**
  > Create `backend/app/services/alert_categorizer.py`.
  > - `class AlertCategorizer`:
  >   - `__init__(self, redis, llm)`.
  >   - `async def classify(target: InvestigationTarget) -> tuple[str, str]` — returns `(category, source)` where source ∈ `{"keyword","regex","llm"}`.
  >   - **Phase 1:** `HGET runbook:keyword_index <kw>` for each whitespace token of `target.alert_name.lower()` and each `target.labels` value. First hit wins.
  >   - **Phase 2:** iterate `ALERT_CATEGORY_PATTERNS`; first regex match wins. Special-case: if `target.lender_api_name` is set and no match yet, default to `trace_latency`.
  >   - **Phase 3:** LLM call wrapped in `_llm_span("classify_alert", model)`, system prompt = "You are an SRE classifier. Given an alert name and the list of known categories (with their descriptions from active runbooks), return exactly one category token or `unknown`." User prompt includes active-runbook metadata via `runbook_service.list_all(..., status='approved')`. Temperature 0.
  >   - On all three phases miss → return `("unknown", "none")`.
  >
  > Module-level `alert_categorizer: AlertCategorizer | None = None`. Lazy-init at startup.
- **Expected output:** `alert_categorizer.py`.
- **Test:** `pytest backend/tests/test_alert_categorizer.py`:
  > - keyword phase: seed Redis `runbook:keyword_index` with `cpu_high → pod_cpu`, classify an alert titled "cpu_high usage"; expect `(pod_cpu, keyword)`.
  > - regex phase: alert "HighCPU on prod" → `(cpu_high, regex)`.
  > - LLM phase: mock the LLM to return `pod_crash`; alert "something weird" → `(pod_crash, llm)`.

### Task 4.5 — InvestigationService
- **Goal:** Webhook-create, upsert, timeline, findings, patterns.
- **Prereqs:** 4.2, 4.4.
- **Prompt:**
  > Create `backend/app/services/investigation_service.py` with `class InvestigationService`.
  > Methods:
  > - `async def _upsert_incident(db, payload, source)` — `WebhookEvent` row + dedupe Zenduty via `zenduty_incident_id` or Grafana via `grafana_fingerprint`.
  > - `async def _sync_incident(db, inv, payload, source)` — status/severity/assignee sync from provider.
  > - `async def _create_alert_event(db, inv, payload)` — adds a kind=`alert_received` `InvestigationEvent`.
  > - `async def _track_alert_pattern(db, target)` — upsert `AlertPattern` row by `(alert_title_hash, kfuse_base_url)`.
  > - `async def create_from_zenduty_webhook(db, payload)` — extract + classify + upsert + patterns + return `Investigation`.
  > - `async def create_from_grafana_webhook(db, payload)` — same for Grafana.
  > - `async def get_investigation_context(db, investigation_id) -> dict` — bundles target + runbook context.
  > - `async def add_event(db, inv_id, kind, payload)`
  > - `async def add_finding(db, inv_id, finding_type, title, description, severity, evidence, recommendations)`
  > - `async def get_timeline(db, inv_id)` → events in order.
  > - `async def get_findings(db, inv_id)` → findings severity-ranked.
  >
  > Module-level `investigation_service = InvestigationService()`.
- **Expected output:** Service module.
- **Test:** `pytest backend/tests/test_investigation_service.py` with a Zenduty fixture → asserts `Investigation` row created, `WebhookEvent` row stored, `AlertPattern` touched.

### Task 4.6 — Zenduty REST client
- **Goal:** Ack endpoint + incident fetch.
- **Prereqs:** 4.1.
- **Prompt:**
  > Create `backend/app/integrations/zenduty.py` with `class ZendutyClient`.
  > - `async def acknowledge_incident(incident_id)`
  > - `async def resolve_incident(incident_id)`
  > - `async def get_incident(incident_id)`
  > - `async def list_recent_incidents(since: datetime)` — for sync.
  > - Uses `httpx.AsyncClient`, bearer `ZENDUTY_API_KEY`.
  >
  > Module-level `zenduty_client = ZendutyClient()`.
- **Expected output:** Single file.
- **Test:** `pytest` with mocked httpx — assert correct URLs and headers.

### Task 4.7 — Integrations webhooks
- **Goal:** `/integrations/zenduty/webhook` + `/integrations/grafana/webhook` with X-Webhook-Secret auth.
- **Prereqs:** 4.5.
- **Prompt:**
  > Create `backend/app/api/v1/integrations.py` with `router = APIRouter(prefix="/integrations", tags=["integrations"])`.
  >
  > `POST /zenduty/webhook`: validate `X-Webhook-Secret` matches `settings.ZENDUTY_WEBHOOK_SECRET`. Auto-sniff: if body has `alerts` + `receiver`, route to Grafana handler; else Zenduty. Returns `{investigation_id, triggered_auto_run: bool}`.
  >
  > `POST /grafana/webhook`: validate `X-Webhook-Secret` matches `settings.GRAFANA_WEBHOOK_SECRET`. Same return shape.
  >
  > After `create_from_*_webhook`, if `investigation.severity in ("critical","high")`, call `investigation_runner.start_investigation_run(investigation_id, tenant_id, triggered_by="webhook")` (we build the runner in Phase 6; for now, import lazily inside the handler and wrap the call in try/except ImportError so this task doesn't block Phase 6).
  >
  > Also add a passthrough `/kloudfuse/alerts` GET for debugging (lists live Kloudfuse alerts). You'll flesh this in Task 5.4.
  >
  > Mount in `api/v1/__init__.py`.
- **Expected output:** Router + mount.
- **Test:**
  ```
  curl -X POST http://localhost:8000/api/v1/integrations/zenduty/webhook \
    -H "X-Webhook-Secret: $ZENDUTY_WEBHOOK_SECRET" \
    -H "Content-Type: application/json" \
    -d @backend/tests/fixtures/zenduty_webhook.json
  ```
  Expect 200 with investigation_id. `SELECT COUNT(*) FROM investigations` is 1.

### Task 4.8 — Zenduty 2-way sync job
- **Goal:** APScheduler 30s job to pull Zenduty state.
- **Prereqs:** 4.6, 1.4.
- **Prompt:**
  > Create `backend/app/services/sync_tracker.py` — Redis-locked cursor tracker:
  > - `async def acquire_lock(name, ttl=60) -> bool` (SET NX with TTL).
  > - `async def release_lock(name)`.
  > - `async def get_cursor(name) -> str | None`, `set_cursor(name, value)`.
  >
  > Create `backend/app/services/investigation_sync.py`:
  > - `async def zenduty_sync_tick()` — acquires lock `sync:zenduty`, fetches `list_recent_incidents(since=cursor)`, upserts via `InvestigationService._upsert_incident`, advances cursor.
  >
  > In `scheduler.py`, register the job every 30s. Seed default cursor at startup via `SET NX zenduty:last_sync <now>`.
- **Expected output:** 2 service files + scheduler registration.
- **Test:** Boot backend; logs show the tick firing. `redis-cli GET zenduty:last_sync` advances.

---

## Phase 5 — Kloudfuse integration

### Task 5.1 — KloudfuseClient base
- **Goal:** Single-instance client with auth + error handling.
- **Prereqs:** 0.3.
- **Prompt:**
  > Create `backend/app/integrations/kloudfuse.py` with `class KloudfuseClient`.
  > - `__init__(self, base_url: str, api_key: str)`.
  > - Internal `self._http = httpx.AsyncClient(timeout=30, base_url=base_url)`.
  > - `def _headers() -> dict` — Bearer auth + `X-Kloudfuse-Client: devops-center`.
  > - Private helpers `_get(path, params)`, `_post(path, json)`, both handling 4xx/5xx with structured log and `KloudfuseError` exception.
  > - `class KloudfuseError(Exception)` with `status`, `body`.
- **Expected output:** Base client.
- **Test:** Instantiate with dummy URL; mock httpx; assert `_headers` correct.

### Task 5.2 — Multi-instance registry
- **Goal:** `kloudfuse_registry` reading `KLOUDFUSE_INSTANCES` JSON.
- **Prereqs:** 5.1.
- **Prompt:**
  > Extend `kloudfuse.py`:
  > - `class KloudfuseRegistry` — holds `dict[str, KloudfuseClient]` keyed by base URL.
  > - `def reload_config()` — reads `settings.KLOUDFUSE_INSTANCES` JSON; falls back to `{settings.KLOUDFUSE_API_URL: settings.KLOUDFUSE_API_KEY}` if empty.
  > - `def get_client(base_url: str | None = None) -> KloudfuseClient` — if `None`, returns the first; else exact match or longest-suffix domain match.
  > - `def all_clients() -> list[KloudfuseClient]`.
  > - Module-level `kloudfuse_registry = KloudfuseRegistry()`; call `reload_config()` in lifespan after Redis init.
  > - Also expose module-level `kloudfuse_client` property returning `kloudfuse_registry.get_client()` for callers that don't care about multi-instance.
- **Expected output:** Updated `kloudfuse.py` + lifespan hook.
- **Test:** Boot with `KLOUDFUSE_INSTANCES='{"https://kfuse.example.com":"xxx"}'`; log shows "Loaded 1 Kloudfuse instance".

### Task 5.3 — Prometheus query methods
- **Goal:** Metrics query surface used by investigations + PFC.
- **Prereqs:** 5.2.
- **Prompt:**
  > Add to `KloudfuseClient`:
  > - `async def query_prometheus(expr, start, end, step="30s")` — range query.
  > - `async def query_instant(expr, time=None)` — instant query.
  > - `async def get_cpu_metrics(namespace, service, start, end, step="30s")`.
  > - `async def get_memory_metrics(namespace, service, start, end, step="30s")`.
  > - `async def get_jvm_metrics(namespace, service, start, end, step="30s")`.
  > - `async def get_http_metrics(namespace, service, start, end, step="30s")`.
  > - `async def get_replica_metrics(namespace, service, start, end)`.
  > - `async def get_cloudsql_metrics(instance_id, start, end, step="60s")`.
  >
  > Return `{"series": [...], "status": "success"}` shape, consistent across methods.
- **Expected output:** Methods added.
- **Test:** `pytest` with mocked httpx; assert correct PromQL expressions are sent.

### Task 5.4 — Logs + traces methods
- **Goal:** Full log and trace surface.
- **Prereqs:** 5.3.
- **Prompt:**
  > Add to `KloudfuseClient`:
  > - `async def get_error_logs(namespace, service, start, end, limit=100)`.
  > - `async def get_kubernetes_events(namespace, start, end)`.
  > - `async def get_pod_logs(namespace, pod_name, container, start, end, limit=500)`.
  > - `async def query_log_fingerprints(namespace, start, end, level="ERROR")` — Kfuse `getFpList`.
  > - `async def query_log_samples_by_fingerprint(fp_hash, start, end, limit=20)`.
  > - `async def query_logs_by_trace_id(trace_id, start, end)`.
  > - `async def query_logs_by_namespace(namespace, start, end, query_text=None, limit=200)`.
  > - `async def get_traces(namespace, service, start, end, limit=50)`.
  > - `async def query_traces_graphql(query, variables)` — GraphQL passthrough.
  > - `async def get_alerts()` — live Kloudfuse-managed alert rules.
  > - `async def execute_category_queries(category, target, start, end) -> dict` — dispatches based on `alert_metrics_kb` for the given category.
- **Expected output:** Methods added.
- **Test:** `pytest` with mocked httpx covering 3-4 of these.

### Task 5.5 — Deep link builders
- **Goal:** Kfuse deep links from investigation context.
- **Prereqs:** 5.2.
- **Prompt:**
  > Add module-level functions in `kloudfuse.py`:
  > - `def generate_metrics_link(base_url, namespace, service, start, end) -> str`
  > - `def generate_logs_link(base_url, namespace, service, start, end, query=None) -> str`
  > - `def generate_apm_link(base_url, namespace, service, start, end) -> str`
  > - `def generate_trace_link(base_url, trace_id) -> str`
  > - `def kfuse_apm_traces_link(base_url, namespace, service, start, end, min_duration_ms=None) -> str`
  >
  > All url-encoded; return canonical Kfuse UI URLs.
- **Expected output:** 5 link builders.
- **Test:** `pytest` asserting URL shape.

---

## Phase 6 — Investigation pipeline

### Task 6.1 — Artifact schemas
- **Goal:** Pydantic types for the SSE payloads.
- **Prereqs:** 4.1.
- **Prompt:**
  > Create `backend/app/schemas/__init__.py` and `backend/app/schemas/artifacts.py`.
  >
  > Pydantic v2 models:
  > - `class ArtifactType(StrEnum)`: `metric`, `log`, `finding`, `deep_link`, `k8s_events`, `rca`.
  > - `class Artifact(BaseModel)`: `type: ArtifactType`, `title`, `description` optional, `data: dict`, `deep_links: list[str] = []`, `severity: str | None`, `created_at: datetime`.
  > - Type-specific `data` shapes modeled as discriminated-union helpers: `MetricArtifactData`, `LogArtifactData`, `FindingData`, `DeepLinkData`, `K8sEventsData`, `RcaArtifactData` (with the five sections as required fields).
- **Expected output:** Two schema files.
- **Test:** `.venv/bin/python -c "from app.schemas.artifacts import Artifact, ArtifactType; print(Artifact(type=ArtifactType.metric, title='t', data={}, created_at=__import__('datetime').datetime.utcnow()).model_dump())"`.

### Task 6.2 — Artifact builders
- **Goal:** Convert Kloudfuse responses to `Artifact`s.
- **Prereqs:** 6.1, 5.5.
- **Prompt:**
  > Create `backend/app/services/artifact_builder.py`:
  > - `def build_metric_artifact(title, series, deep_link, severity=None) -> Artifact`
  > - `def build_log_artifact(title, logs, deep_link, severity=None) -> Artifact`
  > - `def build_deep_link_artifact(title, url, description=None) -> Artifact`
  > - `def build_finding_artifact(finding: Finding) -> Artifact`
  > - `def build_k8s_events_artifact(title, events, deep_link) -> Artifact`
  > - `def build_rca_artifact(rca, findings, next_steps, sre_sop_compliance, evidences) -> Artifact` — validates all five strings are non-empty, raises `ValueError` otherwise.
- **Expected output:** Builders module.
- **Test:** `pytest` covering build_rca_artifact's validation.

### Task 6.3 — Agents base
- **Goal:** `BaseAgent`, `Tool`, `AgentContext`, `AgentResult`.
- **Prereqs:** 6.1.
- **Prompt:**
  > Create `backend/app/agents/__init__.py` and `backend/app/agents/base.py`:
  > - `class AgentStatus(StrEnum)`: `pending`, `running`, `completed`, `failed`.
  > - `class FindingSeverity(StrEnum)`: `critical`, `high`, `medium`, `low`, `info`.
  > - `@dataclass class Tool`: `name`, `description`, `fn: Callable`.
  > - `@dataclass class AgentContext`: `investigation_id`, `target: InvestigationTarget`, `runbook_ctx: dict`, `start`, `end`, `kfuse: KloudfuseClient`, `llm`, `db`.
  > - `@dataclass class AgentResult`: `status`, `findings: list[Finding]`, `artifacts: list[Artifact]`, `duration_ms`, `error: str | None`.
  > - `class BaseAgent(ABC)`:
  >   - `name: str`
  >   - `__init__(self)` — registers tools via `_register_tools()`.
  >   - abstract `async def execute(ctx: AgentContext) -> AgentResult`.
  >   - `def register_tool(tool)`.
  >   - `async def run_tool(name, **kwargs)`.
- **Expected output:** Base module.
- **Test:** Import check.

### Task 6.4 — MetricsAgent
- **Goal:** CPU/Memory/HTTP analysis.
- **Prereqs:** 6.3, 5.3.
- **Prompt:**
  > Create `backend/app/agents/metrics.py` with `class MetricsAgent(BaseAgent)`.
  > - `execute(ctx)` — pulls CPU, memory, HTTP metrics for the time window; detects breaches (>80% CPU, >85% memory, >1% error rate); emits `metric` artifacts and `Finding`s with severity based on threshold margin.
- **Expected output:** File.
- **Test:** `pytest` with mocked `KloudfuseClient` returning hot series → asserts a critical finding emitted.

### Task 6.5 — LogAnalysisAgent
- **Goal:** Error log patterns + fingerprinting.
- **Prereqs:** 6.3, 5.4.
- **Prompt:**
  > Create `backend/app/agents/logs.py` with `class LogAnalysisAgent(BaseAgent)`.
  > - `execute(ctx)` — queries ERROR logs + fingerprints for the window; clusters by fingerprint; top-5 patterns become `log` artifacts; a finding per cluster with > 10% of total ERRORs.
- **Expected output:** File.
- **Test:** `pytest` with mock returning two fingerprints.

### Task 6.6 — KubernetesAgent
- **Goal:** Pod state + k8s events.
- **Prereqs:** 6.3, 5.4.
- **Prompt:**
  > Create `backend/app/agents/kubernetes_agent.py` with `class KubernetesAgent(BaseAgent)`.
  > - `execute(ctx)` — pulls k8s events + pod status via KloudfuseClient; findings for Pending/CrashLoopBackOff/OOMKilled/ImagePullBackOff.
- **Expected output:** File.
- **Test:** `pytest` with mock k8s events feed.

### Task 6.7 — TraceAgent
- **Goal:** Distributed trace analysis.
- **Prereqs:** 6.3, 5.4.
- **Prompt:**
  > Create `backend/app/agents/trace_agent.py` with:
  > - Module-level helpers: `async def trace_search(ctx, service, operation=None, limit=50)`, `async def trace_tree(ctx, trace_id)`, `_analyze_latency_waterfall(spans)`, `_find_bottleneck(spans)`, `_analyze_failure_waterfall(spans)`, `async def trace_logs(ctx, trace_id)`, `_extract_real_level(log)`, `_classify_error(log)`, `async def run_trace_pipeline(ctx) -> AgentResult`, `def compute_trend(current, baseline)`.
  > - `class TraceAgent(BaseAgent)` — `execute(ctx)` delegates to `run_trace_pipeline`.
- **Expected output:** File.
- **Test:** `pytest` with mocked traces. Assert waterfall identifies a known bottleneck span.

### Task 6.8 — InvestigationAgent
- **Goal:** Orchestrates sub-agents + LLM RCA synthesis. Enforces 5-section output.
- **Prereqs:** 6.4, 6.5, 6.6, 6.7, 2.4.
- **Prompt:**
  > Create `backend/app/agents/investigation.py` with `class InvestigationAgent`.
  > Methods (split into sub-files if any exceeds 300 LOC — `investigation_metrics.py`, `investigation_logs.py`, `investigation_k8s.py`, `investigation_synth.py`):
  > - `async def _run_metrics_analysis(ctx)`
  > - `async def _run_kubernetes_analysis(ctx)`
  > - `async def _run_log_analysis(ctx)`
  > - `async def _run_trace_analysis(ctx)`
  > - `async def _build_sre_summary(ctx, sub_results)`
  > - `async def _generate_summary(ctx, sub_results) -> str` — THE LLM call. System prompt:
  >   ```
  >   You are an SRE RCA assistant. You MUST respond in exactly five sections, in this order, with these headings verbatim:
  >
  >   ## RCA
  >   ## Findings
  >   ## Next Steps
  >   ## SRE SOP compliance
  >   ## Evidences and link
  >   ```
  > - After generation, validate all five headings are present. If any missing, call `build_fallback_rca(sub_results)` instead.
  > - `async def execute(ctx) -> AgentResult` — fans out sub-analyses in parallel via `asyncio.gather`, then synthesizes, then returns AgentResult with finds + the markdown RCA as an `rca` artifact built via `build_rca_artifact`.
  >
  > File manifest will be several files + model import. List them and wait.
- **Expected output:** InvestigationAgent (possibly split into submodules).
- **Test:** `pytest` with mocked sub-agents + mocked LLM returning a well-formed 5-section response → asserts artifact built; then mocked bad LLM response (4 sections) → asserts fallback used.

### Task 6.9 — Orchestrator + runner
- **Goal:** `run_full_investigation` + `start_investigation_run`.
- **Prereqs:** 6.8, 2.6.
- **Prompt:**
  > Create `backend/app/agents/orchestrator.py` with `class AgentOrchestrator` + module-level `orchestrator = AgentOrchestrator()`.
  > - `async def run_full_investigation(ctx) -> AgentResult` — delegates to `InvestigationAgent().execute(ctx)`.
  >
  > Create `backend/app/services/investigation_runner.py`:
  > - `class ConcurrentRunError(Exception)`, `class RateLimitError(Exception)`.
  > - `async def start_investigation_run(investigation_id, tenant_id, triggered_by) -> InvestigationRun` — rejects with `ConcurrentRunError` if an active run exists.
  > - `async def _execute_run(run_id)` — wraps whole thing in `CostContext(...)`. Calls `_resolve_context`, `orchestrator.run_full_investigation(...)`, `_persist_events(...)`, flushes cost totals, marks run completed.
  > - `async def _resolve_context(db, investigation_id) -> AgentContext`.
  > - `async def _persist_events(db, run, agent_result)` — writes findings + rca message + per-artifact `InvestigationEvent`.
  > - `def build_fallback_rca(sub_results) -> str` — synthesizes a deterministic 5-section markdown from sub-results when the LLM response fails validation.
  > - `async def get_run_status(run_id)`, `async def get_active_run(investigation_id)`, `async def mark_stale_runs(db)` — flips RUNNING runs to FAILED on startup.
  >
  > Call `mark_stale_runs(db)` in lifespan startup after runbook preload.
- **Expected output:** Orchestrator + runner + lifespan hook.
- **Test:** `pytest` covering `start_investigation_run` happy path + `ConcurrentRunError` path.

### Task 6.10 — SSE endpoints
- **Goal:** `/investigate-stream` + runs endpoints + Zenduty ack.
- **Prereqs:** 6.9, 4.7.
- **Prompt:**
  > Create `backend/app/api/v1/investigation_stream.py`:
  > - `router = APIRouter(prefix="/agents", tags=["agents"])`.
  > - `STEP_DESCRIPTIONS: dict[str, str]` — one entry per collect step (cpu_metrics, memory_metrics, http_metrics, error_logs, k8s_events, pod_logs, traces, etc.).
  > - `POST /investigations/{id}/investigate-stream` — returns `StreamingResponse(media_type="text/event-stream")`. Generator:
  >   1. Opens Zenduty auto-ack best-effort (`_auto_acknowledge_zenduty`).
  >   2. Resolves target + runbook context.
  >   3. For each step in `runbook_ctx["collect"]`, `_execute_step(...)` builds artifact + yields `event: investigation_step\ndata: {json}`.
  >   4. After steps, calls `orchestrator.run_full_investigation(...)`, yields `event: rca_ready` with the RCA artifact.
  >   5. Persists everything.
  > - `async def _execute_step(name, ctx)` — dispatches to KloudfuseClient methods + artifact builders.
  > - `async def _auto_acknowledge_zenduty(inv)` — if `zenduty_incident_id` present, call `zenduty_client.acknowledge_incident(...)`; on failure yield `acknowledge_warning` SSE event.
  >
  > Also add:
  > - `POST /investigations/{id}/runs` — starts background run via `start_investigation_run`.
  > - `GET /investigations/{id}/runs` — list.
  > - `GET /investigations/{id}/runs/{run_id}` — detail.
  > - `GET /investigations/{id}/runs/{run_id}/stream` — SSE replay of the run's events.
  > - `GET /investigations/{id}/runs/active`.
  >
  > Mount in `api/v1/__init__.py`.
  >
  > Files touched: 1 new + 1 mount + 1 service used. List them and wait.
- **Expected output:** SSE router + mount.
- **Test:**
  ```
  curl -N -X POST http://localhost:8000/api/v1/agents/investigations/<id>/investigate-stream \
    -H "Cookie: dc_session=..."
  ```
  Expect multiple `event: investigation_step` lines then `event: rca_ready`.

---

## Phase 7 — Frontend core

### Task 7.1 — Frontend scaffold
- **Goal:** Vite + React + TS + Tailwind + Radix + shadcn primitives.
- **Prereqs:** 0.1.
- **Prompt:**
  > Scaffold the frontend in `frontend/`.
  >
  > `npm create vite@latest . -- --template react-ts` (do this inside frontend/). Then:
  > - Install: `tailwindcss postcss autoprefixer @radix-ui/react-* class-variance-authority clsx tailwind-merge @phosphor-icons/react @tanstack/react-query axios react-router-dom zustand`.
  > - Init tailwind: `npx tailwindcss init -p`. Configure `tailwind.config.ts` with content globs, dark mode `class`, our color tokens.
  > - Add `src/lib/utils.ts` with `cn(...)`.
  > - Install Dev: `eslint prettier @typescript-eslint/*` + Vite ESLint config.
  >
  > Create shadcn-style primitives in `frontend/src/components/ui/`:
  > - `Button`, `Badge`, `Card`, `Dialog`, `Input`, `Label`, `Tabs`, `Toast` (via Radix), `ScrollArea`, `Skeleton`, `Separator`, `DropdownMenu`, `Select`, `Combobox` (Radix + cmdk).
  > - Each uses CVA + cn().
  >
  > Add `package.json` scripts: `dev`, `build` (tsc + vite build), `lint`, `format`.
  >
  > Add `vite.config.ts` with proxy: `/api` and `/auth` → `http://localhost:8000`.
  >
  > File manifest will be LARGE (Vite + tailwind + lots of primitives). List top-level files + components/ui tree and wait.
- **Expected output:** `frontend/` fully scaffolded.
- **Test:** `cd frontend && npm install && npm run dev`. Open `http://localhost:3000`. Default React page renders with Tailwind styles applied.

### Task 7.2 — Auth context + login
- **Goal:** AuthContext, /login page, ProtectedRoutes, role gates.
- **Prereqs:** 7.1, 1.2.
- **Prompt:**
  > Build auth on the frontend.
  >
  > Create:
  > - `src/context/AuthContext.tsx` with `useAuth()`, `hasMinRole(user, 'SRE')` helpers. On mount, GET `/auth/me`; redirect to `/login` on 401.
  > - `src/pages/Login.tsx` — single button "Sign in with Yubi SSO" → `window.location.href = '/auth/login'`.
  > - `src/components/ProtectedRoutes.tsx` — wraps children with auth check; redirects to `/login` if unauthed; shows role-denied if `requiredRole` set and user lacks it.
  > - `src/App.tsx` — router with `/login` public, everything else wrapped in ProtectedRoutes.
- **Expected output:** 4 files + App.tsx rewrite.
- **Test:** `npm run dev`; visiting `/` redirects to `/login`; clicking button goes to backend `/auth/login`.

### Task 7.3 — Layout + sidebar
- **Goal:** App chrome.
- **Prereqs:** 7.2.
- **Prompt:**
  > Create:
  > - `src/components/layout/Layout.tsx` — Flex with Sidebar + main content area.
  > - `src/components/layout/Sidebar.tsx` — nav items: Dashboard, Investigations, DeepCheck, Runbooks, Incidents, DeploymentTracker, Cost, OnCall, Bots → Temporal, Settings (role-gated). Icons from `@phosphor-icons/react`.
  > - `src/components/layout/Header.tsx` — user menu + theme toggle.
  > - `src/components/ui/ThemeToggle.tsx` — Zustand theme store at `src/stores/theme.ts`.
- **Expected output:** 4 files.
- **Test:** `npm run dev`; after login mock, chrome renders; nav highlights current route.

### Task 7.4 — api.ts + Axios interceptor
- **Goal:** Central Axios instance + first 2 API objects.
- **Prereqs:** 7.2.
- **Prompt:**
  > Create `frontend/src/services/api.ts`:
  > - Axios instance with `baseURL: '/api/v1'`, `withCredentials: true`.
  > - Response interceptor: on 401, redirect to `/login`.
  > - Named API objects (start with these two, grow later):
  >   - `authApi`: `me()`, `logout()`.
  >   - `runbooksApi`: `list(params)`, `get(id)`, `create(body)`, `update(id, body)`, `remove(id)`, `approve(id, body)`, `reject(id)`, `setActive(id)`, `addKeyword(id, kw)`, `removeKeyword(id, kw)`.
  >
  > Also create `frontend/src/main.tsx` wiring:
  > - `QueryClientProvider` with `defaultOptions: { queries: { staleTime: 60_000, retry: 1 }}`.
  > - `BrowserRouter`.
  > - `AuthProvider`.
- **Expected output:** api.ts + main.tsx rewrite.
- **Test:** Browser DevTools → request to `/api/v1/auth/me` goes out on load.

### Task 7.5 — Investigations list + detail
- **Goal:** List page sorts by `started_at`; detail page consumes SSE.
- **Prereqs:** 7.4, 6.10.
- **Prompt:**
  > Add to `api.ts`:
  > - `investigationsApi`: `list(params)`, `get(id)`, `getTimeline(id)`, `getFindings(id)`, `getRuns(id)`.
  >
  > Create:
  > - `src/pages/Investigations.tsx` — TanStack `useQuery` → list with columns (started_at IST, alert_name, severity, status, assigned_to). Default sort `started_at DESC`.
  > - `src/pages/InvestigationDetail.tsx` — right-pane timeline + findings + chat.
  > - `src/hooks/useInvestigationStream.ts` — opens `EventSource(/api/v1/agents/investigations/${id}/investigate-stream, { withCredentials: true })`; state: `steps: Artifact[]`, `rca: Artifact | null`, `done: bool`. Cleans up on unmount.
  > - `src/components/artifacts/ArtifactRenderer.tsx` — switch on `type`; delegates to `MetricTable`, `LogSample`, `FindingCard`, `K8sEvents`, `DeepLink`.
  > - Primitive artifact components in `src/components/artifacts/`.
  >
  > File manifest will be ~8 files. List them and wait.
- **Expected output:** Investigation pages + artifact renderer.
- **Test:** `npm run dev`. Trigger a webhook (Task 4.7 test). Open investigation; SSE stream populates the timeline live.

### Task 7.6 — Runbook library
- **Goal:** List + detail + create + edit UX with pending changes.
- **Prereqs:** 7.4, 3.4.
- **Prompt:**
  > Create:
  > - `src/pages/RunbookLibrary.tsx` — list with search + category filter.
  > - `src/pages/RunbookDetail.tsx` — markdown render + pending-changes diff panel; SRE+ can edit keywords, SRE_Admin can approve/reject/set-active.
  > - Markdown render via `react-markdown` + `remark-gfm` + shiki for code.
- **Expected output:** 2 pages + install deps.
- **Test:** Navigate to `/runbooks`; create one via API; appears in list. Open detail; approve flow works.

---

## Phase 8 — DeepCheck / Post-Flight

### Task 8.1 — sre_checks skeleton
- **Goal:** Vendored engine package at `backend/sre_checks/` (NOT inside app/).
- **Prereqs:** 0.2.
- **Prompt:**
  > Create `backend/sre_checks/__init__.py`, `backend/sre_checks/scripts/__init__.py`, `backend/sre_checks/scripts/post_deployment_check.py` with `class PostDeploymentCheck` + entry `async def run(config: dict) -> dict`. Also:
  > - `backend/sre_checks/checks/__init__.py`
  > - `backend/sre_checks/checks/utils.py` — `percentile`, `window_split`, `label_match` helpers.
  > - `backend/sre_checks/checks/service_registry.py` — registry mapping check name → class.
  >
  > The `PostDeploymentCheck.run(config)` orchestrates individual checks (empty for now — later tasks fill each in).
- **Expected output:** Skeleton tree.
- **Test:** Import check.

### Task 8.2 — pod_status check
- **Prereqs:** 8.1.
- **Prompt:**
  > Create `backend/sre_checks/checks/pod_status.py` with `class PodStatusCheck`.
  > - `async def run(config, kfuse_client) -> dict`
  > - Queries deployment's pod list; classifies each pod by age (new / stable / stale per deploy window) and by phase (Running / Pending / CrashLoopBackOff / etc.); returns summary + per-pod detail.
- **Expected output:** 1 check file.
- **Test:** `pytest` with mock responses.

### Task 8.3 — grafana_metrics check
- **Prereqs:** 8.1.
- **Prompt:**
  > Create `backend/sre_checks/checks/grafana_metrics.py` with `class GrafanaMetricsCheck`.
  > - Queries CPU/memory/HTTP metrics for pre-vs-post deploy windows; detects regressions using percentile shift.
  > - Returns per-metric verdict (`pass / warn / fail`).
- **Expected output:** 1 check file.
- **Test:** `pytest`.

### Task 8.4 — kfuse_traces check
- **Prereqs:** 8.1.
- **Prompt:**
  > Create `backend/sre_checks/checks/kfuse_traces.py` with `class KfuseTracesCheck`.
  > - Compares trace latency p50/p95/p99 and error rate between pre-deploy and post-deploy windows.
  > - Identifies top-N regressed operations.
  > - Returns verdict + per-operation delta table.
  >
  > File will be large. Factor out helpers into `kfuse_traces_helpers.py` if it goes over 400 LOC.
- **Expected output:** 1-2 files.
- **Test:** `pytest` with synthetic trace sets.

### Task 8.5 — kafka_health + log_analysis
- **Prereqs:** 8.1.
- **Prompt:**
  > Create `backend/sre_checks/checks/kafka_health.py` — GraphQL queries for consumer lag per topic + partition; verdict based on configurable thresholds.
  > Create `backend/sre_checks/checks/log_analysis.py` — ERROR/WARN counts pre-vs-post; verdict on ratio increase.
- **Expected output:** 2 files.
- **Test:** `pytest`.

### Task 8.6 — temporal_health check
- **Prereqs:** 8.1.
- **Prompt:**
  > Create `backend/sre_checks/checks/temporal_health.py` — queries Temporal failures via namespace list for the deploy window; verdict on new-vs-pre-deploy failure rate.
- **Expected output:** 1 file.
- **Test:** `pytest`.

### Task 8.7 — deepcheck_executor
- **Goal:** Backend-side runner for PFC + region/cluster scoping.
- **Prereqs:** 8.6, 5.2, 1.3.
- **Prompt:**
  > Create `backend/app/services/deepcheck_executor.py`:
  > - `async def _resolve_kfuse_instance_for_cluster(cluster_name) -> KloudfuseClient` — domain-suffix match.
  > - `async def _resolve_region_for_cluster(cluster_name) -> str` — 24h Redis cache at `pfc:cluster_region:{cluster}`.
  > - `def _environment_from_cluster_name(name) -> str` — pure classifier (dev/stage/prod).
  > - `async def build_sre_config(marker, resolved_cluster, kfuse_client) -> dict`.
  > - `async def run_post_flight_checks(marker_id, job_id, run_category: str)` — THE entry point. Wires engine, drives checks, emits SSE events via `post_flight_job.emit_event`, persists `post_flight_runs` row with release_tag/marker_id/deployment_id FKs.
  > - `async def _classify_pods_by_age(pods, deploy_time)` + 6 `_normalize_*` helpers for the sections.
- **Expected output:** Big service file.
- **Test:** `pytest` with heavy mocking of the engine + kfuse_client → asserts a `post_flight_runs` row written and status events emitted.

### Task 8.8 — PostFlightJob + queue
- **Goal:** Redis-backed job state + per-deployment queue.
- **Prereqs:** 8.7, 1.3.
- **Prompt:**
  > Create:
  > - `backend/app/services/post_flight_job.py`:
  >   - `class PostFlightJob` dataclass (id, marker_id, deployment_id, status, created_at, started_at, finished_at, progress, error).
  >   - `create_job`, `get_job`, `claim_job`, `update_status`, `emit_event` (XADD to Redis Stream `aa:` NOPE — use `pfc:events:{job_id}` LIST + `LPUSH` + 1h TTL), `subscribe_events` (BLPOP-based async generator).
  >   - `cancel_job`, `heartbeat`.
  > - `backend/app/services/post_flight_queue.py`:
  >   - `try_start_or_queue(deployment_id, job_id)` — atomic LPUSH; returns position.
  >   - `advance_queue(deployment_id)`.
  >   - `release_running(deployment_id)`.
  >   - `requeue_start_failure`, `heartbeat_running`, `cancel_queued`, `update_progress`, `get_queue_state`.
  >
  > Create `backend/app/services/post_flight_reconcile.py`:
  > - `async def resume_queued_post_flight()` — 15s APScheduler tick that picks up queued jobs if running stalled.
  >
  > Register in scheduler.
- **Expected output:** 3 services + scheduler hook.
- **Test:** Enqueue 2 jobs; assert queue positions; second starts when first releases.

### Task 8.9 — post_flight_logs (non-LLM)
- **Goal:** The Kfuse fingerprint check with deep links. No summarizer.
- **Prereqs:** 5.4.
- **Prompt:**
  > Create `backend/app/services/post_flight_logs.py`:
  > - `async def check_logs_via_kfuse(ctx) -> dict` — ERROR/WARN/INFO counts via Loki `count_over_time`; distinct fingerprint templates via `query_log_fingerprints`; sample logs via `query_log_samples_by_fingerprint`; builds three deep links (`_build_kfuse_logs_link` for ERROR, WARN, INFO).
  > - `def _severity_from_template(template) -> str`.
  > - Returns `{"error_count", "warn_count", "info_count", "top_templates": [...], "links": {...}}`.
  >
  > Module docstring: "Non-LLM only. Do NOT add a summarizer — see $1.3K vs $50 incident."
- **Expected output:** Single file.
- **Test:** `pytest` with mocks.

### Task 8.10 — report + summary
- **Goal:** Aggregate + AI summary.
- **Prereqs:** 8.7, 2.4.
- **Prompt:**
  > Create `backend/app/services/post_flight_report.py`:
  > - `async def build_report(run_id) -> dict` — pulls `post_flight_runs` row + per-check sections, aggregates.
  >
  > Create `backend/app/services/post_flight_summary.py`:
  > - `async def generate_ai_summary(report) -> str` — LLM-composed executive summary (NOT a 5-section RCA — PFC summaries are free-form). Wrapped in `_llm_span`.
- **Expected output:** 2 files.
- **Test:** `pytest` with mocked LLM.

### Task 8.11 — DeepCheck API
- **Goal:** All `/deepcheck` routes.
- **Prereqs:** 8.10, 8.8.
- **Prompt:**
  > Create `backend/app/api/v1/deepcheck.py` with `router = APIRouter(prefix="/deepcheck", tags=["deepcheck"])`.
  > Endpoints:
  > - `GET /orgs`, `/orgs/{org}/products`, `/services`, `/services/{name}`, `/kfuse/label-values`
  > - `POST /run` (ad-hoc), `POST /reload`
  > - HAL-probe: `POST /probe/launch`, `POST /probe/callback`, `GET /probe/{run_id}`, `POST /probe/{run_id}/wait`
  > - `POST /inventory/refresh` (AdminUser; 409 if in-flight), `GET /inventory/sync-status`
  > - `POST /post-flight/discover`, `POST /post-flight/cancel/{job_id}`, `GET /post-flight/queue`, `GET /post-flight/deploy-time`, `POST /post-flight/run`, `POST /post-flight/batch-run`
  > - `GET /post-flight/stream/{job_id}` — SSE via `post_flight_job.subscribe_events`.
  > - `POST /post-flight/regenerate-summary/{run_id}`, `GET /post-flight/poll/{job_id}`
  > - `GET /post-flight/history`, `GET /post-flight/history/filters`, `GET /post-flight/releases`, `GET /post-flight/status/{job_id}`, `GET /post-flight/report/{job_id}`
  > - `GET /post-flight/release/{release_tag}`, `GET /post-flight/release/{release_tag}/run/{run_id}`
  >
  > Mount in `api/v1/__init__.py`. File manifest = 1 new + 1 edit.
- **Expected output:** Router + mount.
- **Test:** `curl /api/v1/deepcheck/post-flight/queue` returns `[]`.

### Task 8.12 — DeepCheck frontend
- **Prereqs:** 8.11, 7.4.
- **Prompt:**
  > Build DeepCheck frontend pages:
  > - `src/pages/DeepCheck.tsx` with tabs: Post-Flight, Releases, History, Alert Audit (link to Workspace).
  > - `src/pages/ReleasePostFlight.tsx` — per release-tag view.
  > - `src/pages/ReleasePostFlightRun.tsx` — per-run detail.
  > - `src/components/post-flight/InfoPanel.tsx`, `RunChecksModal.tsx`, `DuplicateRunDialog.tsx`.
  > - `src/components/layout/DeepCheckLayout.tsx` nested router.
  > - Extend `api.ts` with `postFlightApi` (every endpoint above).
  > - SSE consumption via `new EventSource(...)` inline in the page.
  >
  > File manifest = ~7 new files + api.ts edit. List and wait.
- **Expected output:** Full DeepCheck UI.
- **Test:** `npm run dev`; `/deepcheck/post-flight` renders queue.

---

## Phase 9 — Deployment tracker

### Task 9.1 — Deployment schema
- **Prereqs:** 4.1, 8.11.
- **Prompt:**
  > Create models:
  > - `backend/app/models/deployment.py` — `Deployment(id, tenant_id, service, namespace, cluster_name, product, team, ...aggregates (last_marker_at, release_tag, image_tag, rollback_count), created_at, updated_at)`.
  > - `backend/app/models/deployment_marker.py` — `DeploymentMarker(id, deployment_id FK, release_tag, image_tag, triggered_by, is_rollback, cluster_endpoint, marker_at, extra JSONB)`.
  > - `backend/app/models/pfc_scheduled_run.py` — `PfcScheduledRun(id, marker_id FK, sequence int, run_category str, run_id FK nullable, status str, scheduled_at, fired_at nullable, release_tag str)`. Unique `(marker_id, sequence)`.
  > - Also create `backend/app/models/post_flight_run.py` — `PostFlightRun(id, job_id unique, deployment_id FK nullable, marker_id FK nullable, release_tag str nullable, run_category str, status str, report JSONB, summary TEXT nullable, started_at, finished_at)`. Indexes on `release_tag`, `(release_tag, service)`.
  >
  > One migration `add_deployment_tables_w03_jan2027.py`. Seed_data reflects.
- **Expected output:** 4 models + migration + seed update.
- **Test:** Migration clean.

### Task 9.2 — Marker webhook
- **Prereqs:** 9.1, 4.1.
- **Prompt:**
  > Create `backend/app/api/v1/deployment_tracker_webhook.py`:
  > - `router = APIRouter(prefix="/deployment-marker", tags=["deployment-marker"])`.
  > - `POST /webhook` (X-Webhook-Secret auth) — parses marker, resolves cluster via `_resolve_cluster_name(cluster_value)` (hits `clusters` table by endpoint or name), resolves rollback flag, recalcs deployment aggregates.
  > - After persistence, schedules T+0 / T+15 / T+30 via `_trigger_followup_pfc(marker, sequence, delay_minutes)` using APScheduler one-shot `DateTrigger`. Each creates a `pfc_scheduled_runs` row.
  > - Secondary fanout: `_process_secondary_fanout(marker)` — image-based match across `deployment_inventory` (Task 9.5).
  > - `GET /marker/{marker_id}/pfc-schedule` — returns T+0/T+15/T+30 status.
  >
  > Mount in `api/v1/__init__.py`.
- **Expected output:** Router + mount.
- **Test:** `curl -X POST /api/v1/deployment-marker/webhook -H "X-Webhook-Secret:..." -d '{}'` — asserts marker + 3 scheduled rows.

### Task 9.3 — Recover pending schedules on startup
- **Prereqs:** 9.2, 1.4.
- **Prompt:**
  > In `deployment_tracker_webhook.py` (or a sibling `_startup.py`), add:
  > - `async def _recover_pending_pfc_schedules()` — SELECT PENDING rows from `pfc_scheduled_runs`; for each not-yet-fired row, re-register APScheduler `DateTrigger` job.
  >
  > Call this in lifespan startup AFTER `mark_stale_runs()`.
- **Expected output:** Function + lifespan hook.
- **Test:** Enqueue a T+15 schedule, kill backend before T+15, restart; logs show reregistration; it fires on time.

### Task 9.4 — Deployment inventory
- **Prereqs:** 5.4.
- **Prompt:**
  > Create models:
  > - `backend/app/models/deployment_inventory.py` — `DeploymentInventory(cluster, namespace, deployment, image_repository, image_tag, first_seen_at, last_seen_at)` with composite PK `(cluster, namespace, deployment, image_repository, image_tag)`. NO delete on sync.
  > - `DeploymentInventorySync(id=1, last_synced_at, duration_ms, errored bool)` — single-row metadata.
  >
  > Create `backend/app/services/deployment_inventory_service.py`:
  > - `async def refresh_inventory()` — pulls Kfuse snapshot of all running pods per cluster, UPSERTs by PK, updates `last_seen_at`.
  > - `async def fetch_dropdown_values(cluster, namespace=None)` — for UI dropdowns.
  > - `async def resolve_webhook_deployment(image_repository, image_tag) -> list[DeploymentInventory]` — for marker fanout.
  > - `async def cancel_inflight_discovery()` — graceful.
  >
  > One migration `add_deployment_inventory_w03_jan2027.py`. Seed_data reflects.
- **Expected output:** 2 models + 1 service + migration + seed update.
- **Test:** `POST /api/v1/deepcheck/inventory/refresh` populates rows. `GET /api/v1/deepcheck/inventory/sync-status` returns last_synced_at.

### Task 9.5 — DeploymentTracker frontend
- **Prereqs:** 9.4, 7.4.
- **Prompt:**
  > Build `src/pages/DeploymentTracker.tsx` — deployment table (last marker, aggregates, rollback count), marker drill-down showing T+0/T+15/T+30 PFC schedule + outcomes. Extend `api.ts` with `deploymentTrackerApi`.
- **Expected output:** Page + api addition.
- **Test:** Trigger marker → appears in UI.

---

## Phase 10 — Extended Monitoring

### Task 10.1 — EM service
- **Prereqs:** 9.3.
- **Prompt:**
  > Create `backend/app/services/extended_monitoring_service.py`:
  > - `def normalize_em_config(cfg)` — defaults duration + frequency.
  > - `async def get_em_status(marker_id) -> dict`.
  > - `async def activate_extended_monitoring(marker_id, duration_minutes, frequency_minutes)` — inserts rows into `pfc_scheduled_runs` with sequence 3+, run_category='em', registers APScheduler slots.
  > - `async def disable_extended_monitoring(marker_id)` — cancels pending EM rows + APScheduler jobs.
  > - `async def _register_em_slot(sched, marker_id, sequence, fire_at)`.
  > - `async def _trigger_em_pfc(scheduled_run_id)`.
  > - `async def recover_pending_em_runs()` — startup re-registration for sequence ≥ 3 PENDING rows.
  >
  > In lifespan, after `_recover_pending_pfc_schedules()`, call `await recover_pending_em_runs()`.
- **Expected output:** Service + lifespan hook.
- **Test:** Activate EM; rows appear; disable; rows cancelled.

### Task 10.2 — EM routes + UI
- **Prereqs:** 10.1.
- **Prompt:**
  > Create `backend/app/api/v1/deployment_marker_em.py`:
  > - `POST /deployment-marker/{marker_id}/em/activate`
  > - `POST /deployment-marker/{marker_id}/em/disable`
  > - `GET /deployment-marker/{marker_id}/em/status`
  >
  > Mount in `api/v1/__init__.py`.
  >
  > Frontend: add EM panel to `DeploymentTracker.tsx` marker drill-down + `api.ts` methods.
- **Expected output:** Router + mount + frontend edit.
- **Test:** Activate via UI; status reflects.

---

## Phase 11 — Alert Auditor

### Task 11.1 — Package skeleton
- **Prereqs:** 0.2.
- **Prompt:**
  > Create `backend/alert_auditor/` as a top-level vendored package (sibling of `app/`, NOT inside app/).
  > Subpackages: `audit/`, `terraform/`, `grafana/`, `repo/`, `report/`, `utils/`. Each with `__init__.py`.
  > `backend/alert_auditor/utils/logging.py` — stdlib logging setup for the vendored engine (separate from backend's structlog).
  >
  > Add `backend/alert_auditor/` to `backend/pyproject.toml` ruff sources.
- **Expected output:** Tree.
- **Test:** Import check.

### Task 11.2 — Terraform parser
- **Prereqs:** 11.1.
- **Prompt:**
  > Create `backend/alert_auditor/terraform/models.py` with `@dataclass class TFAlert`, `TFContactPointConfig`.
  > Create `backend/alert_auditor/terraform/parser.py` with `class TerraformParser`:
  > - `parse_file(path) -> list[TFAlert]`
  > - `_strip_hcl_quotes(value) -> str`
  >
  > Use `python-hcl2` dep (add to `requirements.txt`).
- **Expected output:** 2 files + dep.
- **Test:** `pytest` with a fixture HCL file.

### Task 11.3 — Grafana client
- **Prereqs:** 11.1.
- **Prompt:**
  > Create `backend/alert_auditor/grafana/client.py` with `class GrafanaClient` — REST wrapper for `/api/v1/provisioning/alert-rules/*`, `/api/alertmanager/grafana/config/api/v1/alerts`. Bearer auth.
  > Create `backend/alert_auditor/grafana/models.py` with `@dataclass class GrafanaAlertRule`.
  > Create `backend/alert_auditor/grafana/cached_state.py` with `class GrafanaGlobalState` — snapshot container.
- **Expected output:** 3 files.
- **Test:** `pytest` with mocked httpx.

### Task 11.4 — GitSync
- **Prereqs:** 11.1.
- **Prompt:**
  > Create `backend/alert_auditor/repo/git_sync.py` with `class GitSync` + `@dataclass class RepoSyncResult(sha, changed_files, error)`.
  > - `sync(url, pat, dest) -> RepoSyncResult` — shallow clone or pull; returns current SHA.
- **Expected output:** 1 file.
- **Test:** `pytest` with a local scratch repo (`git init` in TMPDIR).

### Task 11.5 — Compare
- **Prereqs:** 11.2, 11.3.
- **Prompt:**
  > Create `backend/alert_auditor/audit/compare.py`:
  > - `class ValidationStatus(StrEnum)`, `class DriftStatus(StrEnum)`.
  > - Functions: `validate_contact_point`, `validate_query`, `validate_threshold`, `validate_labels`, `assess_drift`, `detect_unmanaged_rules`, `compare_template_rule_to_tf`, `compute_field_deltas`.
- **Expected output:** 1 file.
- **Test:** `pytest` covering 2-3 functions with fixtures.

### Task 11.6 — Live check + history + threshold advisor
- **Prereqs:** 11.3.
- **Prompt:**
  > Create:
  > - `backend/alert_auditor/audit/live_check.py` — `class LiveChecker` (query_prometheus-style sanity checks) + `LiveCheckStatus` + `LiveCheckResult` + `_percentile`.
  > - `backend/alert_auditor/audit/history.py` — `class HistoryAnalyzer` + `@dataclass class AnomalyReport`.
  > - `backend/alert_auditor/audit/threshold_advisor.py` — `class ThresholdAdvisor` + `@dataclass class ThresholdRecommendation`.
  > - `backend/alert_auditor/audit/folder_discovery.py` — `@dataclass class AuditTarget`.
- **Expected output:** 4 files.
- **Test:** `pytest`.

### Task 11.7 — Pipeline + orchestrator
- **Prereqs:** 11.5, 11.6.
- **Prompt:**
  > Create:
  > - `backend/alert_auditor/pipeline.py` with `@dataclass class AuditFinding`, `@dataclass class AuditResult` (with `to_html/to_csv/to_dict` + `_group_findings`), `class AuditPipeline` (orchestrates per-folder).
  > - `backend/alert_auditor/orchestrator.py` with `class MultifolderOrchestrator` (ThreadPoolExecutor fan-out), `@dataclass class ConsolidatedResult`.
  > - `backend/alert_auditor/report/html_renderer.py` + `consolidated_html.py` + `csv_writer.py` + `xlsx_writer.py` + Jinja templates.
- **Expected output:** Pipeline + orchestrator + 4 report modules.
- **Test:** End-to-end `pytest` with mocked HCL + Grafana responses.

### Task 11.8 — Backend integration
- **Prereqs:** 11.7.
- **Prompt:**
  > Create models:
  > - `backend/app/models/alert_audit.py` — `AlertAuditTemplate`, `AlertAuditRun`, `ResourceTag`. All per CLAUDE.md shapes.
  > - `backend/app/models/template_override.py` — `TemplateOverride(template_id FK, product str, rule_mutations JSONB, exclusions JSONB, updated_at)`.
  > Create services:
  > - `backend/app/services/audit_executor.py` — `run_alert_audit(job)`, `_run_repo_compliance`, `_evaluate_sanity_grid`, `_persist_audit_run`, SHA-cache helpers.
  > - `backend/app/services/audit_store.py` — CRUD for the 4 tables.
  > - `backend/app/services/audit_job.py` — Redis `aa:{job_id}:*` SSE replay.
  > - `backend/app/services/policy_resolver.py` — `resolve_effective_policy(template, overrides)`.
  > Create router:
  > - `backend/app/api/v1/alert_audit.py` with the 20+ endpoints from the Master Prompt.
  > Create frontend:
  > - `frontend/src/pages/AlertAuditWorkspace.tsx` + `frontend/src/components/audit/*` (ComplianceMatrix, CoverageHeatmap, ExclusionPanel, HistoryDrawer, PolicyComposer, RuleCard) + `frontend/src/hooks/useAuditWorkspace.ts` + `usePolicyPreview.ts`.
  > - `api.ts` → add `auditApi`.
  >
  > Migration `add_alert_audit_tables_w04_jan2027.py`. Seed_data reflects.
  >
  > File manifest = ~15 files. List them and wait.
- **Expected output:** Full subsystem.
- **Test:** `POST /api/v1/deepcheck/audit/sync` → repo cloned; `/trigger` → SSE stream; report persisted.

---

## Phase 12 — Temporal Failure Bot

### Task 12.1 — Temporal tables
- **Prereqs:** 4.1.
- **Prompt:**
  > Create `backend/app/models/temporal_failure.py` with all SIX tables:
  > - `TemporalMonitor` (singleton MONITOR_ID, `posting_enabled`, `webhook_ciphertext`, cycle_started_at, next_cycle_at, last_cycle_at, last_sent_at, poll_interval_minutes, watched_namespaces JSONB, backfill_request JSONB, worker_seen_at, worker_name)
  > - `TemporalNamespaceState` (PK `(monitor_id, cluster_name, namespace)`, poll checkpoints)
  > - `TemporalFailureReport` (unique `(monitor_id, cluster_name, namespace, window_id, fingerprint)`)
  > - `TemporalBotCycle` (poll-cycle history)
  > - `TemporalFailureOccurrence` (unique `(monitor_id, namespace, workflow_id, run_id)`)
  > - `TemporalIgnoreRule` (partial-unique on `(monitor_id, COALESCE(cluster_name,''), workflow_type, COALESCE(reason,''))`)
  >
  > One migration `add_temporal_bot_tables_w04_jan2027.py`. Reflect in seed_data.
- **Expected output:** 1 model file + migration + seed update.
- **Test:** Migration clean.

### Task 12.2 — TemporalFailureClient
- **Prereqs:** 12.1.
- **Prompt:**
  > Create `backend/app/integrations/temporal_failures.py` with `class TemporalFailureClient`:
  > - `__init__(base_host, auth='bearer'|'none', api_key_env=None, api_shape='cloud_saas'|'static')`
  > - `async def list_namespaces()`
  > - `async def list_failed_workflows(namespace, start, end, next_token=None)`
  > - `async def get_workflow(namespace, workflow_id, run_id)`
  > - `class PollCancelled(Exception)`
  > - Helper `def to_rfc3339(dt)`.
  >
  > Handles both the Temporal Cloud SaaS REST shape AND the static-URL self-hosted shape.
- **Expected output:** 1 file.
- **Test:** `pytest` with mocked httpx for both shapes.

### Task 12.3 — instances.py (cluster registry)
- **Prereqs:** 12.2.
- **Prompt:**
  > Create `backend/app/services/temporal_failures/__init__.py` and `instances.py`:
  > - `@dataclass class ClusterInstance` (name, api_shape, api_base_host, ui_base_url, auth, api_key_env, display_label).
  > - `DEFAULT_CLUSTERS = [cloud(instance), mena(instance)]` — Cloud uses Temporal SaaS REST; MENA uses https://temporal.go-yubi.ae.
  > - `def load_clusters() -> list[ClusterInstance]` — reads `settings.TEMPORAL_CLUSTERS` JSON, falls back to DEFAULT_CLUSTERS.
  > - `def _instance_from_entry(entry) -> ClusterInstance` — validates name regex `^[a-z0-9][a-z0-9_-]{0,31}$`.
  > - `def catalog_for_api() -> list[dict]` — for `/temporal-failures/instances` UI.
- **Expected output:** 1 file + package `__init__`.
- **Test:** `pytest` — default has 2 clusters; `TEMPORAL_CLUSTERS='[{"name":"extra","api_shape":"static",...}]'` returns 1.

### Task 12.4 — discovery.py
- **Prereqs:** 12.3.
- **Prompt:**
  > Create `backend/app/services/temporal_failures/discovery.py`:
  > - `DISCOVERY_STALE_DAYS = 7`
  > - `def discovery_cutoff() -> datetime` — now - 7 days.
  > - `async def discover_namespaces_for_cluster(client, cluster) -> list[str]` — pages through namespaces.
  > - `async def _record_namespaces(db, monitor, cluster_name, namespaces) -> int` — UPSERT `temporal_namespace_state` with `last_seen_at = now`.
  > - `def register_discovery(scheduler)` — APScheduler job every 10 min.
- **Expected output:** 1 file.
- **Test:** `pytest` with mocked client.

### Task 12.5 — monitor.py
- **Prereqs:** 12.4.
- **Prompt:**
  > Create `backend/app/services/temporal_failures/monitor.py`:
  > - `def build_clients(settings, clusters) -> dict[str, TemporalFailureClient]` — one per instance; missing API key env → None entry.
  > - `def group_key(cluster_name, namespace, wf_type, reason) -> str` — `sha256` hash of all four; EXCEPT when `cluster_name == "cloud"` preserve the pre-cluster-name hash so Cloud group history survives.
  > - `async def run_cycle(db, monitor, clients, settings) -> dict` — the poll loop; lock row via SELECT ... FOR UPDATE before inserting occurrences; applies ignore rules; writes `temporal_failure_reports` + `temporal_bot_cycles` + `temporal_failure_occurrences`.
  > - `BACKFILL_PERMANENT_ERRORS = {"cluster_clients_missing", ...}`.
  > - `def register_monitor(scheduler)` — APScheduler job per `monitor.poll_interval_minutes`.
  > - `async def stop_monitor()` — cancel in-flight.
  >
  > Readiness: cycle fails only when EVERY watched namespace routes to a missing client.
- **Expected output:** 1 big file.
- **Test:** `pytest` end-to-end with two mocked clients + two namespaces.

### Task 12.6 — Slack + ignore rules + routes
- **Prereqs:** 12.5.
- **Prompt:**
  > Create:
  > - `backend/app/services/temporal_failures/slack_format.py` — formats a reports batch into Slack Block Kit per cluster (one message per cluster for grouping).
  > - `backend/app/services/temporal_failures/ignore_rules.py` — `load_rules()`, `matches(rule, cluster, wf_type, reason)`.
  > - `backend/app/services/temporal_failures/settings.py` — `get_monitor(db)`, `update_monitor(db, patch)`.
  > - `backend/app/services/temporal_failures/read_models.py` — `list_groups(db, filters)`, `get_group_detail(db, group_key)`, `list_cycles(db)`.
  > - `backend/app/services/temporal_failures/policy.py` — misc helpers.
  > - `backend/app/services/temporal_failures/crypto.py` — encrypt/decrypt Slack webhook URL (AES-GCM via `cryptography`).
  >
  > Create `backend/app/api/v1/temporal_failures.py` with `router = APIRouter(prefix="/temporal-failures", tags=["temporal-failures"])`:
  > - `GET /instances` → `catalog_for_api()`.
  > - `GET /namespaces` → from `temporal_namespace_state`.
  > - `GET /groups`, `GET /groups/{group_key}`.
  > - `GET /cycles`.
  > - `POST /ignore` / `GET /ignore` / `DELETE /ignore/{id}`.
  > - `GET /monitor`, `PATCH /monitor`.
  > - `POST /backfill` — enqueues a `backfill_request`.
  >
  > Mount in `api/v1/__init__.py`.
  >
  > File manifest = 7 service files + 1 router + 1 mount. List and wait.
- **Expected output:** Full backend side.
- **Test:** `curl /api/v1/temporal-failures/instances` returns the default 2.

### Task 12.7 — Temporal frontend
- **Prereqs:** 12.6, 7.4.
- **Prompt:**
  > Build:
  > - `src/pages/TemporalFailures.tsx` — tabs: Groups, Cycles, Ignore, Health.
  > - `src/components/temporal-failures/NamespacePicker.tsx` — multi-select grouped by instance with "Unassigned" bucket for namespaces in inventory but not in any configured cluster.
  > - `src/components/temporal-failures/FailureGroupDetail.tsx` — uses per-group `cluster_name` to pick the right `ui_base_url` for "Open in Temporal" link.
  > - Plus: `FailureGroups.tsx`, `BotActivityRail.tsx`, `BotControls.tsx`, `BotHealth.tsx`, `BotOverview.tsx`, `IgnoreList.tsx`, `PollCycles.tsx`.
  > - `src/types/temporalFailure.ts` — DTOs.
  > - Extend `api.ts` with `temporalFailuresApi`.
  >
  > File manifest = 10 files + api edit. List and wait.
- **Expected output:** Full frontend.
- **Test:** `/bots/temporal` renders instances + namespace picker.

---

## Phase 13 — Other subsystems

### Task 13.1 — Incidents tracker
- **Prereqs:** 4.1, 7.4.
- **Prompt:**
  > Model `backend/app/models/incident.py` — `Incident(id, tenant_id, title, severity, status, ownership_team, rca_theme, rca_summary, rca_link, detection_source, detection_at, acknowledged_at, mitigated_at, resolved_at, product, loans_failed int, total_loans_day int, customers_impacted int, investigation_id FK nullable, created_at, updated_at)`.
  > Migration + seed.
  > Service `backend/app/services/incident_service.py` + router `backend/app/api/v1/incidents.py` (CRUD + search).
  > Frontend `src/pages/IncidentTracker.tsx` + `IncidentDetail.tsx` + api extension.
- **Expected output:** Full subsystem.
- **Test:** Create via UI, appears in list.

### Task 13.2 — OnCall
- **Prereqs:** 4.1, 1.4.
- **Prompt:**
  > Model `backend/app/models/oncall_data.py` — `OncallData(id, team, user_name, user_email, schedule_name, start_at, end_at, source str, synced_at)`.
  > Service `backend/app/services/oncall_service.py` + `oncall_sync.py` (7-day refresh job registered in scheduler).
  > Router `backend/app/api/v1/oncall.py` (list schedules, override, add member).
  > Frontend `src/pages/OnCall.tsx` + `src/components/oncall/*`.
- **Expected output:** Full subsystem.
- **Test:** Trigger sync → rows populate.

### Task 13.3 — Chat / Agent WebSocket
- **Prereqs:** 6.9.
- **Prompt:**
  > Service `backend/app/services/chat_service.py` — `async def answer(session_id, message, investigation_id)` using `get_llm()` + runbook context.
  > Service `backend/app/services/websocket_hub.py` — connection manager.
  > Router `backend/app/api/v1/agent_ws.py` — `WebSocket /agent-ws/{session_id}`.
  > Router `backend/app/api/v1/chat.py` — HTTP fallback.
- **Expected output:** Services + routers.
- **Test:** `wscat -c ws://localhost:8000/api/v1/agent-ws/test` sends a message, receives streamed tokens.

### Task 13.4 — Clusters mgmt
- **Prereqs:** 4.1.
- **Prompt:**
  > Service `backend/app/services/cluster_service.py` — CRUD.
  > Router `backend/app/api/v1/clusters.py` (CRUD).
  > Script `backend/scripts/seed_clusters.py` — reads a CSV (from env or arg) and upserts rows. Idempotent.
- **Expected output:** Service + router + script.
- **Test:** `.venv/bin/python scripts/seed_clusters.py sample_clusters.csv` populates rows.

### Task 13.5 — Learning service
- **Prereqs:** 4.1.
- **Prompt:**
  > Service `backend/app/services/learning_service.py` — surfaces `alert_patterns` rows where `needs_review=true`.
  > Router `backend/app/api/v1/learning.py` — `GET /learning/uncategorised`, `POST /learning/{id}/categorise`.
- **Expected output:** Service + router.
- **Test:** After a few unknown-classification webhooks, `/learning/uncategorised` returns them.

---

## Phase 14 — Ops + deployment

### Task 14.1 — Dockerfiles
- **Prereqs:** 0.2, 7.1.
- **Prompt:**
  > Create `devops/docker/backend/Dockerfile` — multi-stage (builder with deps, runtime slim-python). Non-root user. `CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]`.
  > Create `devops/docker/frontend/Dockerfile` — node builder stage + nginx runtime stage. Serves `/dist` via nginx; proxies `/api` and `/auth` upstream.
  > Create `devops/docker/frontend/nginx.conf`.
- **Expected output:** 3 files.
- **Test:** `docker build -t devops-backend:local -f devops/docker/backend/Dockerfile backend/` succeeds. Same for frontend.

### Task 14.2 — Kustomize base
- **Prereqs:** 14.1.
- **Prompt:**
  > Create under `k8s/base/`:
  > - `kustomization.yaml`
  > - `namespace.yaml`
  > - `configmap.yaml` (non-secret config)
  > - `external-secret.yaml` (ESO manifest for all secrets)
  > - `backend-deployment.yaml` + `backend-service.yaml`
  > - `frontend-deployment.yaml` + `frontend-service.yaml`
  > - `redis-deployment.yaml` + `redis-service.yaml`
  > - `serviceaccount.yaml` (+ IRSA annotation placeholder)
  > - `virtualservice-backend.yaml` + `virtualservice-frontend.yaml` (Istio VS)
  > - `nginx-configmap.yaml`
- **Expected output:** Full base tree.
- **Test:** `kustomize build k8s/base/` emits valid YAML.

### Task 14.3 — Overlays
- **Prereqs:** 14.2.
- **Prompt:**
  > Create `k8s/overlays/dev/` + `k8s/overlays/prd/`, each with:
  > - `kustomization.yaml` referencing `../../base`
  > - overlay patches for `configmap`, `external-secret`, `virtualservice-backend`, `virtualservice-frontend`, `harbor-registry-secret` (dev only), `nginx`, `serviceaccount` (prd IRSA role).
- **Expected output:** Two overlay trees.
- **Test:** `kustomize build k8s/overlays/dev/` and `kustomize build k8s/overlays/prd/` both clean.

### Task 14.4 — ArgoCD ApplicationSets
- **Prereqs:** 14.3.
- **Prompt:**
  > Create `devops/argocd/non-prod/applicationset.yaml` targeting dev clusters with `k8s/overlays/dev/`.
  > Create `devops/argocd/prd/applicationset.yaml` targeting prd clusters with `k8s/overlays/prd/`.
  > SyncWave annotations ensure configmaps apply before deployments.
- **Expected output:** 2 files.
- **Test:** `kubectl apply --dry-run=client -f devops/argocd/non-prod/applicationset.yaml`.

### Task 14.5 — Jenkins pipeline
- **Prereqs:** 14.1.
- **Prompt:**
  > Create `devops/pipelines/jenkins/Jenkinsfile` — stages: lint (ruff + npm run lint), test (pytest + vitest if present), build (docker build backend + frontend), push to Harbor, update `k8s/overlays/{env}/kustomization.yaml` image tag, commit back (deploy via ArgoCD auto-sync).
- **Expected output:** 1 file.
- **Test:** Syntax-check in Jenkins (if available) — otherwise visual.

### Task 14.6 — Scripts
- **Prereqs:** 14.1.
- **Prompt:**
  > Fill in `scripts/`:
  > - `build-backend.sh`, `build-frontend.sh`, `build-mcp.sh` — docker build wrappers.
  > - `dev-backend.sh`, `dev-frontend.sh`, `dev-infra.sh` — local dev shortcuts.
  > - `rebuild-backend.sh` — down/up + rebuild image.
  > - `run-mcp.sh` — runs mcp-servers/kloudfuse locally.
- **Expected output:** Scripts.
- **Test:** `./scripts/build-backend.sh` builds the image.

### Task 14.7 — OTEL export + secret guardrail
- **Prereqs:** 1.5.
- **Prompt:**
  > Flesh out `app/core/otel.py` with OTLP HTTP exporter if `OTEL_EXPORTER_OTLP_ENDPOINT` set.
  > Create `backend/app/services/secret_guardrail.py` — scan incoming webhook payloads for known secret patterns (AWS keys, GitHub tokens, Bearer-looking strings) and drop them with a WARNING before persistence.
  > Wire the guardrail into the two webhook handlers in `api/v1/integrations.py`.
- **Expected output:** OTEL + guardrail + handler patches.
- **Test:** Post a webhook with a dummy secret; log shows redaction; `webhook_events.payload` has secret masked.

---

## Phase 15 — Final verification

### Task 15.1 — End-to-end smoke test
- **Prereqs:** 7.5, 6.10.
- **Prompt:**
  > Write `backend/tests/test_e2e_investigation.py` — pytest that:
  > 1. POSTs a Zenduty webhook fixture to the real test client.
  > 2. Waits for the Investigation row.
  > 3. Opens `/investigate-stream` via `httpx` streaming.
  > 4. Asserts the stream yields at least one `investigation_step` + one `rca_ready` event.
  > 5. Asserts the final `InvestigationMessage` body contains all five section headings.
  > 6. Asserts `llm_cost_records` has at least one row for the investigation.
  >
  > LLM calls can be against the real proxy (if creds set) or mocked via a fixture provider.
- **Expected output:** E2E test.
- **Test:** `.venv/bin/pytest backend/tests/test_e2e_investigation.py -v` green.

### Task 15.2 — Hard-rule compliance scan
- **Prereqs:** All prior.
- **Prompt:**
  > Create `backend/scripts/check_hard_rules.py`:
  > - Scans for string references in SQLAlchemy relationships → fail if any.
  > - Scans alembic/versions filenames → fail if any lack `w\d+_[a-z]+\d+` pattern.
  > - Scans every change to `app/models/` for a matching entry in `scripts/seed_data.py`.
  > - Scans for `import boto3` outside `app/core/llm.py` → fail (AWS SDK restriction).
  > - Scans for `lucide-react` import on the frontend → fail.
  >
  > Run it; fix anything flagged.
- **Expected output:** Compliance script + fixes.
- **Test:** `.venv/bin/python scripts/check_hard_rules.py` exits 0.

### Task 15.3 — Final code review
- **Prereqs:** 15.2.
- **Prompt:**
  > Run `/code-review max` on the entire working tree (or `/code-review ultra` if ultracode enabled). Report every finding. DO NOT fix any — just list them so I can triage.
- **Expected output:** Finding list.
- **Test:** User triage.

---

# Appendix A — Dependency graph

```
Phase 0 → Phase 1 → Phase 2 → Phase 3 → Phase 4 → Phase 5 → Phase 6 → Phase 7 ──→ (Core slice done)
                                                         └→ Phase 8 → Phase 9 → Phase 10 ──→ (PFC done)
                                                         └→ Phase 11 ──→ (Alert audit done)
                                                         └→ Phase 12 ──→ (Temporal bot done)
                                                         └→ Phase 13 ──→ (Chat, incidents, oncall, clusters, learning)
Phase 14 may start after Phase 7.
Phase 15 is last.
```

# Appendix B — Running tally

- **Phases:** 15
- **Tasks:** ~70
- **Est. backend LOC at completion:** ~18k (close to current)
- **Est. frontend LOC:** ~20k
- **Est. elapsed on your side if you work full-time:** 4–6 weeks
- **Biggest risk factors (watch for these):**
  1. The 5-section RCA validation — if the LLM drifts, `build_fallback_rca` will trigger a lot. Keep Task 6.8's system prompt tight.
  2. 3-phase classifier Phase-1 Redis index must be rebuilt on every runbook mutation. Audit `_invalidate(category)` is called from every mutation path (Task 3.3).
  3. PFC release-tag grouping (Task 9.1): forgetting the `(release_tag)` index on `post_flight_runs` makes the Releases tab slow.
  4. Temporal bot group_key preservation for Cloud (Task 12.5). If you break the hash, every pre-existing Cloud group splinters.
  5. Cost accumulator ContextVar inheritance (Task 2.6). `asyncio.create_task(coro, context=copy_context())` or Python 3.11+ auto-copy — verify in test.

# Appendix C — Known questions / decisions I still owe you

- **CSV/JSON upload UX for AWS metadata.** I did not spec it; when you get to that (DeepCheck target picker), you'll need to design it. It's deferred to a future task pack.
- **Catalyst subsystem.** Deliberately excluded. If product wants it back, add a new phase.
- **MCP servers beyond Kloudfuse (K8s/AWS/GCP/Jira/Slack).** None exist today. If you want them, that's separate phases — each is another full task pack.
- **The 3488-LOC InvestigationAgent.** Task 6.8 asks you to split it. If Claude resists the split, that's fine — the only hard rule is 5-section RCA output; LOC is advisory.
- **`backend/sre_checks/` is vendored.** Today it's maintained in-repo. Decide at Phase 8 whether it should become a separate git submodule.
