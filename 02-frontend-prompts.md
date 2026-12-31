# Frontend prompts

Run these after Backend 01 to 17, in order. Start a **new** coding session for each prompt, and give it this message with the right name filled in:

```
Read docs/00-shared-spec.md fully. Then carry out only the prompt "Frontend 01" in docs/02-frontend-prompts.md. Do not start any other prompt.
```

## Prompts in this file

- Frontend 01: App layout, navigation and login
- Frontend 02: Integrations
- Frontend 03: Incidents and alerts
- Frontend 04: Investigation page
- Frontend 05: Investigation history, search and chat
- Frontend 06: Settings

---

## Frontend 01: App layout, navigation and login

### Goal

Create the frontend project with its design system, API client, navigation, login and role handling.

### Prerequisites

- Backend 01 to 17 are complete, and the API runs on port 8000.
- Node.js 22 LTS.

Read `docs/00-shared-spec.md`, sections 2, 4.1, 4.3 and 8.

### Files to create

- `frontend/package.json`, `vite.config.ts`, `tsconfig.json`, Tailwind, ESLint, Prettier and Vitest configuration
- `frontend/src/app/`: `router.tsx`, `providers.tsx`, `AppShell.tsx`, `theme.css`
- `frontend/src/api/`: `client.ts`, `types.ts`, `auth.ts`
- `frontend/src/features/auth/`: `LoginPage.tsx`, `AuthProvider.tsx`, `RoleGate.tsx`
- `frontend/src/components/`: the shared components in spec section 8.2, except `DynamicForm` and `SafeMarkdown`
- `frontend/src/test/`: MSW server, handlers and render helper
- Tests next to each file

### API endpoints used

`GET /auth/config`, `POST /auth/login`, `GET /auth/oidc/start`, `POST /auth/logout`, `GET /auth/me`

### Requirements

1. **Project.** Use the libraries in the spec, with TypeScript strict and no `any`. In development, Vite proxies `/api` to port 8000, so the browser uses one origin.
2. **Theme.** Put every colour in CSS variables for light and dark, including the severity and status colours in spec section 8.3. Follow the system theme by default, with a switch remembered in local storage. Set the theme before first paint to avoid a flash.
3. **API client.** One typed `request` function that sends cookies, adds `X-CSRF-Token` to changing requests, supports cancellation, handles 204, and turns errors into an `ApiError` with status, code, message, details and request ID. Keep the CSRF token in memory only.
4. **Expired sessions.** On 401 from any call except login and the first `/auth/me`, clear cached data and go to `/login` with the current path as `return_to`. On `csrf_failed`, reload `/auth/me` and retry once.
5. **Types.** Write types for every schema in spec section 4 and the report in section 7. Later prompts only import them.
6. **Query settings.** Do not retry 4xx errors. Retry others twice.
7. **Login page.** Show the methods that `/auth/config` allows. The single sign-on button is a normal page navigation. Show clear messages for wrong credentials, a locked account and `?error=sso_failed`. Accept a `return_to` only if it starts with one `/` and is a path within the app.
8. **Layout.** A sidebar with Incidents, Investigations, Integrations, and Settings for administrators only. Follow the widths in spec section 8.3. The user menu shows name, role, theme and log out. Include a "skip to content" link.
9. **Routes.** Add every path in spec section 8.1, loaded on demand. Unfinished pages show a simple "Not built yet" page. `/` goes to `/incidents`. Add a not-found page, a no-permission page and an error boundary.
10. **Roles.** `RoleGate` and `useHasRole` control what is shown. The API remains the real protection.

### Tests

- Login: success, each error, both methods and only one method.
- An expired session returns to the original page after login. An external `return_to` is ignored.
- The CSRF header is sent on changes and not on reads.
- Navigation for each role, and direct access to a page without permission.
- Shared components: status text is present without relying on colour. Run an automated accessibility check on the layout and login page.

### Acceptance criteria

- [ ] `npm run dev` works against the real API: log in, reload, log out.
- [ ] The layout works at 1440, 900 and 375 pixels wide, in both themes, with the keyboard alone.
- [ ] `npm run lint`, `npm run typecheck`, `npm test` and `npm run build` all pass.

---

## Frontend 02: Integrations

### Goal

Let administrators browse the catalogue, configure a tool, test it, and turn it on or off. Forms are built from the API, so a new backend plugin needs no frontend change.

### Prerequisites

- Frontend 01 is complete and its tests pass.

Read `docs/00-shared-spec.md`, sections 4.4, 5.7 and 8. Reuse the API client, types and shared components.

### Files to create

- `frontend/src/api/integrations.ts`
- `frontend/src/components/DynamicForm.tsx`, `frontend/src/components/SecretInput.tsx`
- `frontend/src/features/integrations/`: `IntegrationsPage.tsx`, `IntegrationCard.tsx`, `CatalogueCard.tsx`, `IntegrationFormPage.tsx`, `ConnectionTestPanel.tsx`
- Tests

### API endpoints used

`GET /integration-types`; `GET` and `POST /integrations`; `GET`, `PATCH` and `DELETE /integrations/{id}`; `POST /integrations/test`; `POST /integrations/{id}/test`, `/enable` and `/disable`

### Requirements

#### List page

1. Two sections: **Configured** and **Add an integration**. Provide search and a category filter for both, kept in the URL.
2. A configured card shows the name, type, category, health with the last test time, any error message, and an on/off switch. Its menu has Edit, Test connection and Delete.
3. A catalogue card shows the name, description, category and number already configured, with an "Add" button. Several instances of one type are allowed.
4. Use a generic icon per category. Do not add vendor logos.
5. Turning on shows a pending state while the backend tests the connection. On `integration_not_tested`, return the switch to off and show the message on the card. Turning off asks for confirmation, and says that investigations will stop using it.
6. If nothing is enabled, explain that investigations need at least one integration, and suggest metrics and logs first.
7. Viewers and responders see everything read-only.

#### Dynamic form

8. Support every field type in the spec: `string`, `text`, `url`, `integer`, `boolean`, `enum`, `string_list` and `key_value`. Build the Zod schema from the field list. Apply `show_when`, including fields that depend on a hidden field. Never send hidden fields.
9. An unknown field type shows a clear message instead of breaking the page.
10. **Secrets.** A stored secret appears as "Saved" with Replace and Clear buttons; there is nothing to reveal. Send only secrets that were replaced or cleared. Use password inputs with `autocomplete="new-password"`. Keep values in form state only: never in the URL, local storage, query cache or logs. Clear them after saving.
11. When an `endpoint` field changes and secrets are stored, explain at once that credentials must be entered again, and require them. Handle `secrets_required` from the API in the same way.
12. Show API errors next to the matching field, such as `config.url`, and put others at the top.
13. **Test connection** works before saving, using the values in the form, with `integration_id` when editing. Show progress, result, message and time taken. Changing any field marks the result as out of date.
14. Offer "Save" and "Save and enable". Tell the user that changing the configuration turns the integration off until it is tested again.
15. Warn before leaving with unsaved changes.
16. Deleting requires confirmation that names the integration and says that past investigations are kept.

### Tests

- Render the form from a made-up type that uses every field type and nested conditions.
- Create, edit without touching a secret, replace a secret, clear a secret, and change the URL.
- Assert the exact request body in each case.
- Test connection: success, failure and out-of-date result.
- Enable failure returns the switch to off.
- Read-only view for other roles.
- After saving, no secret value remains in the page or the query cache.

### Acceptance criteria

- [ ] All 11 integration types can be configured with no code specific to one type.
- [ ] Prometheus can be added through its own URL and through Grafana.
- [ ] A user always knows whether an integration is on, healthy and tested.
- [ ] Lint, type checks, tests and build all pass.

---

## Frontend 03: Incidents and alerts

### Goal

Show incidents with filters, show one incident with its alerts, and start an investigation.

### Prerequisites

- Frontend 01 and 02 are complete and their tests pass.

Read `docs/00-shared-spec.md`, sections 4.5, 4.6 and 8.

### Files to create

- `frontend/src/api/incidents.ts`, `frontend/src/api/investigations.ts`
- `frontend/src/features/incidents/`: `IncidentListPage.tsx`, `IncidentFilters.tsx`, `IncidentDetailPage.tsx`, `AlertList.tsx`, `CreateIncidentDialog.tsx`, `StartInvestigationDialog.tsx`
- Tests

### API endpoints used

`GET` and `POST /incidents`, `GET` and `PATCH /incidents/{id}`, `POST /incidents/{id}/investigations`

### Requirements

#### List

1. Columns: severity, number and title, service, environment, status, start time and age, alert count, and latest investigation with its root cause and confidence.
2. Filters: status, severity, source, service, environment, time range and search. Default to open and acknowledged. Keep filters in the URL, and make browser back and forward work. Wait 300 ms after typing before searching.
3. Load more with the cursor. Refresh every 15 seconds while the tab is visible, without moving the scroll position or dropping loaded pages. If new incidents appear while the user is scrolled down, show a "New incidents" button.
4. Below 768 pixels, show cards instead of a table.
5. Tell apart "no incidents yet", which links to webhook settings for administrators, and "no incidents match these filters", which offers to clear them.

#### Detail

6. The header shows severity, number, title, status, source link, service, environment, cluster, namespace, start time and duration. Responders can change status and severity.
7. List alerts, with firing ones first. Each opens to show summary, value, labels, annotations and a link to its source. Show all alert text as plain text. Make a link only from `http` and `https` addresses, opened with `rel="noopener noreferrer"`.
8. List investigations, newest first, with status, trigger, root cause, confidence and duration.
9. **Start investigation** opens a dialog with an optional question, then goes to the new investigation. If one is active, the button becomes "View running investigation". For `llm_not_configured`, link administrators to the LLM settings and tell others to contact an administrator.
10. Refresh every 10 seconds while the incident is not resolved.

#### Create

11. Responders can create an incident with the fields in the spec, and an option to investigate at once.

### Tests

- Filters to URL and back, combined filters, paging and refresh.
- Loading, both empty states and errors.
- Start: success, one already active, no LLM.
- An alert containing `<img onerror>` and a `javascript:` link is harmless.
- Controls for each role, and the narrow layout.

### Acceptance criteria

- [ ] A filtered list can be shared by copying its address.
- [ ] An incident sent by webhook appears within 15 seconds without a reload.
- [ ] An investigation can be started in two clicks from an incident.
- [ ] Lint, type checks, tests and build all pass.

---

## Frontend 04: Investigation page

### Goal

Show an investigation as it happens, then its report: root cause, evidence, impact, recommended actions and missing data.

### Prerequisites

- Frontend 01 to 03 are complete and their tests pass.

Read `docs/00-shared-spec.md`, sections 4.6, 4.7, 7 and 8.

### Files to create

- `frontend/src/api/investigationStream.ts`: the reducer and `useInvestigationStream` hook
- `frontend/src/components/SafeMarkdown.tsx`
- `frontend/src/features/investigations/`: `InvestigationPage.tsx`, `InvestigationHeader.tsx`, `ActivityFeed.tsx`, `ToolCallItem.tsx`, `ToolCallDrawer.tsx`, `report/ReportView.tsx`, `report/RootCause.tsx`, `report/EvidenceList.tsx`, `report/Impact.tsx`, `report/Timeline.tsx`, `report/Actions.tsx`, `report/MissingData.tsx`
- Tests

### API endpoints used

`GET /investigations/{id}`, `GET /investigations/{id}/events`, `POST /investigations/{id}/cancel`, `GET /investigations/{id}/tool-calls`, `GET /investigations/{id}/tool-calls/{tool_call_id}`, `POST /incidents/{id}/investigations`

### Requirements

#### Live data

1. Always open the stream from event 0, so notes and steps can be rebuilt for finished investigations too. Take the header and report from the detail request.
2. Use the browser's `EventSource` with named events. Close it on `stream.end` and when leaving the page.
3. Process events with a pure reducer. Ignore any `seq` already seen. Never let an old event replace a newer status from the detail request.
4. `EventSource` reconnects by itself. If it closes with an error, reload the detail to check the session, then reopen after the last `seq`, waiting 1, 2, 5 and then 10 seconds. Show a small "Reconnecting" notice without clearing the page.
5. Group rapid events so the page redraws at most about 10 times a second.

#### While running

6. The header shows the incident, status, elapsed time, step count such as "Step 6 of up to 25", tool call count, cost if known, and a Cancel button for responders. Do not show a percentage, because the number of steps is not known in advance.
7. The activity feed shows, for each step, the note and then its tool calls. Each tool call shows the integration, a plain name for the tool, its status and time, and its summary when finished. Add an expandable query and a link to the source.
8. Treat `no_data` as neutral, not as an error. Show failed tools calmly, with the reason and "The investigation continued without this data".
9. Follow new activity only while the user is at the bottom; otherwise show "Jump to latest". Announce step changes to screen readers, but not every event.

#### Report

10. When the report is ready, show it first and collapse the activity feed below it. Do not move the page if the user is reading; show a "Report ready" button instead.
11. Sections, in this order: summary; root cause with confidence; recommended actions; impact; evidence; timeline; other causes considered; missing data; notifications sent.
12. **Inconclusive** results have their own neutral look and wording. Never present them as an identified cause.
13. For `partial`, a banner explains which limit or error applied. For `failed`, show the reason and "Try again". For `cancelled`, show what was collected.
14. **Evidence** links work in both directions: a reference such as E1 jumps to and highlights that item, and each item opens its tool call. The drawer shows parameters, query, time taken, source link and the stored result, as a formatted and searchable view. Load results only when opened, and handle large, cut and expired ones.
15. **Actions** are grouped by priority and show steps, risk and reason. Commands have a copy button and **no run button**. If `changes_infrastructure` is true, show "Changes infrastructure. Review before running."
16. **Missing data** is always visible when present, with the suggested fix. Administrators get a link to Integrations.
17. "Copy as Markdown" copies the full report.
18. `SafeMarkdown` allows no raw HTML or images, and only `http`, `https` and in-app links.

### Tests

- The reducer: normal order, repeats, replay after a reconnect, and unknown event types.
- The stream hook with a fake `EventSource`: opening, reconnecting, ending and closing on exit.
- Running, completed, partial, failed, cancelled and inconclusive views.
- Evidence links, the drawer with large and expired results, and copying.
- Unsafe text in notes, summaries and results is harmless.
- Keyboard and accessibility checks.

### Acceptance criteria

- [ ] Reloading in the middle of a run shows the same activity, with nothing missing or repeated.
- [ ] Restarting the API during a run recovers by itself.
- [ ] Every claim in the report can be followed to its query and result.
- [ ] An investigation with 100 tool calls stays smooth.
- [ ] Lint, type checks, tests and build all pass.

---

## Frontend 05: Investigation history, search and chat

### Goal

Help users find past investigations and ask follow-up questions about any of them.

### Prerequisites

- Frontend 01 to 04 are complete and their tests pass.

Read `docs/00-shared-spec.md`, sections 4.6, 4.7, 6.7 and 8.

### Files to create or change

- Create `frontend/src/features/investigations/`: `InvestigationListPage.tsx`, `InvestigationFilters.tsx`, `chat/ChatPanel.tsx`, `chat/ChatMessage.tsx`, `chat/ChatInput.tsx`
- Create `frontend/src/api/messages.ts`
- Change `frontend/src/api/investigations.ts`, `frontend/src/api/investigationStream.ts` and `InvestigationPage.tsx`
- Tests

### API endpoints used

`GET /investigations`, `GET` and `POST /investigations/{id}/messages`, `GET /investigations/{id}/events`

### Requirements

#### History

1. Columns: incident and run number, root cause, confidence, status, severity, service, trigger and person, start time and duration.
2. Search and filters: status, confidence, severity, service and time range, kept in the URL. Reuse the filter, table, paging and narrow layout from the incident list.
3. Show running investigations with a live status, refreshing every 10 seconds only while any visible one is active.
4. Give separate messages for "none yet" and "no matches".

#### Chat

5. Put chat in a side panel at 1280 pixels and wider, and below the report on smaller screens. It is available once the investigation has finished.
6. Before the first message, offer up to 3 suggestions based on the report, such as "What evidence rules out a traffic spike?" Build them in code from alternative causes, missing data and actions.
7. After sending, show the user's message at once and the reply as in progress. Reopen the event stream after the last `seq`. Show tools used for the reply inside it, matched by `message_id`, and keep them out of the main activity feed.
8. Replies are shown with `SafeMarkdown`. Refs such as T7 open the tool call drawer.
9. Enter sends, and Shift+Enter adds a line. Do not send while an input method is composing text. Show the count near the 4,000 character limit. Keep unsent text if sending fails.
10. Allow one question at a time, and explain why sending is unavailable. If another user has asked one, show it, because everyone shares the same chat. For `chat_reply_pending`, reload the messages.
11. A failed reply shows the reason and "Ask again".
12. Viewers can read but not send, and see why.
13. If the stream cannot connect while a reply is pending, check the messages every 5 seconds instead.

### Tests

- History filters, search, paging, and refreshing only when needed.
- Chat: sending, tools during a reply, completion, failure and asking again.
- A pending reply after a page reload.
- A second user's question arriving.
- Keyboard use, composing text, the length limit and unsafe Markdown.
- The viewer role.

### Acceptance criteria

- [ ] A past investigation can be found by a word from its root cause.
- [ ] A follow-up answer shows which tools it used and links to their results.
- [ ] Reloading while a reply is pending loses nothing.
- [ ] Lint, type checks, tests and build all pass.

---

## Frontend 06: Settings

### Goal

Give administrators pages for users and roles, LLM providers, investigation settings, webhooks and the audit log.

### Prerequisites

- Frontend 01 to 05 are complete and their tests pass.

Read `docs/00-shared-spec.md`, sections 4.3, 4.8 and 8. Reuse `SecretInput`, the connection test panel, tables and filters.

### Files to create

- `frontend/src/api/`: `users.ts`, `llmProviders.ts`, `settings.ts`, `webhooks.ts`, `auditLogs.ts`
- `frontend/src/features/settings/`: `SettingsLayout.tsx`, `UsersPage.tsx`, `LlmProvidersPage.tsx`, `LlmProviderForm.tsx`, `InvestigationSettingsPage.tsx`, `WebhooksPage.tsx`, `AuditLogPage.tsx`, `SetupChecklist.tsx`
- Tests

### API endpoints used

`GET /users`, `PATCH /users/{id}`; all `/llm-providers` routes; `GET` and `PATCH /settings`; all `/webhook-endpoints` routes; `GET /audit-logs`

### Requirements

1. **Access.** Administrators only. Others see the no-permission page.
2. **Users.** Show name, email, role, how the role was set, login method, last login and state. Explain each role in one line. Changing a role or deactivating asks for confirmation. Explain that a role set here no longer follows single sign-on groups. Show a clear message for `last_admin`. Users cannot deactivate themselves. There is no invite button; say that people appear after their first single sign-on.
3. **LLM providers.** List with name, provider, model, health and default marker. Show only the fields a provider needs:

   | Provider | Fields besides name, model, token limits and prices |
   |---|---|
   | `anthropic`, `openai` | API key |
   | `azure_openai` | API key, base URL, API version |
   | `bedrock` | AWS region; explain that it uses the server's IAM role |
   | `openai_compatible` | base URL, optional API key |

   Follow the same secret rules as integrations. The model is free text, with no built-in list that would go out of date. Unlike integrations, a provider must be saved before it is tested, so offer "Save and test". Explain that without prices, cost may be unknown.
4. **Investigation settings.** Automatic investigation on or off, with severities; each limit with its range and a one-line explanation; and custom instructions with a character count. State that the instructions are sent to the LLM and must not contain credentials. Changes affect new investigations only.
5. **Webhooks.** Create, rename, enable, disable, rotate and delete. After creating or rotating, show the token **once**, with a copy button and a warning that it cannot be shown again. Remove it from memory when the dialog closes. Show setup steps for Zenduty, Grafana and generic sources, with the correct address and a `curl` example that uses a placeholder token. Recommend a header over a token in the address. Offer an HMAC secret for Grafana and generic sources. Rotating warns that the old token stops working at once.
6. **Audit log.** Newest first, with filters for action, user and time. Show details in plain words.
7. **Setup checklist.** On the incident page, show administrators what remains: add an LLM provider, enable an integration, and create a webhook. Each item links to its page. Hide the checklist when all are done.

### Tests

- Users: role change, deactivation and `last_admin`.
- Providers: fields for each type, exact request bodies, save and test, default, and refusal to delete the default.
- Settings: ranges, saving part of the settings and API errors.
- Webhooks: the token is shown once and is gone from the page and query cache after closing.
- Audit filters, and the checklist in each state.
- Access for other roles.

### Acceptance criteria

- [ ] From an empty installation, an administrator can finish all setup in the browser.
- [ ] No stored credential can be viewed anywhere.
- [ ] Every page in spec section 8.1 is built, and no "Not built yet" page remains.
- [ ] Lint, type checks, tests and build all pass.
