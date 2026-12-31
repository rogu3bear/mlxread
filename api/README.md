# mlxread-api

The delivery worker behind MLXRead's **contact form** and **in-app problem
reports**. It turns both into an email to the public role address
`info@mlxread.com`. Maildesk selects the private operator from that exact
recipient, so no private operator address is exposed to users or shipped in
the app.

## What it does

| Route | Caller | Behavior |
|---|---|---|
| `POST /contact` | website contact form (proxied same-origin via the Pages worker) | Validates + honeypots the submission, then emails it (reply-to the sender). |
| `POST /report` | the macOS app's Settings → Report | Accepts a multipart debug `.zip` (≤ 5 MiB) + optional email/description, stores it in R2, and emails the maintainer with a download link and the bundle attached. Gated by an app token. |
| `GET /d/:id` | maintainer (link in the email) | Streams a stored debug bundle. `id` is a 128-bit random token; objects are never listed publicly. |
| `GET /health` | — | Liveness. |

Delivery is **Cloudflare Email Routing** via the `send_email` binding, which is
**restricted** to `info@mlxread.com` so the Worker cannot be turned into an
open relay. Maildesk routes that public identity to the private operator.

## Bindings (`wrangler.jsonc`)

- `EMAIL` — Email Routing send binding, restricted to `info@mlxread.com`.
- `REPORTS` — R2 bucket `mlxread-reports` for debug bundles.
- `RL` — KV namespace for best-effort rate limiting (contact keyed on email,
  report keyed on IP).
- Vars: `PUBLIC_CONTACT_EMAIL`, `FROM_EMAIL` (both use the public MLXRead
  domain), `ALLOWED_ORIGIN`, `APP_TOKEN` (ships in the app;
  a low-friction gate, not a real secret).

## Prerequisites

`info@mlxread.com` must be an active Maildesk route and an allowed Email
Routing destination for this Worker before deployment. Prove both provider
acceptance and terminal inbox receipt with a bounded form canary; a successful
Worker invocation alone is not delivery proof.

## Optional shared outbound allowance

Unconfigured installations keep their existing behavior. To limit the two
single-recipient endpoints, bind `MAIL_BUDGET` to a fresh 32-character lowercase
hex grant ID, a colon and a decimal allowance from 1 to 30. This is a finite
slice of an independently reconciled account budget. It never renews itself.
Do not configure it until all writers have disjoint allocations and the
previous 32 days of usage, pending operations and unknown outcomes are covered.

Before activation, verify the private REPORTS bucket, lifecycle exclusions and
conditional writes. All serving versions must use the same bucket and grant.
The operator must provide `control/outbound-v1.json` with matching `grant` and numeric `limit`,
`starts` and `expires` in Unix milliseconds (maximum 24 hours), and a `spent`
array of opaque reservation IDs. Only a new, fully funded grant starts empty.
The download endpoint accepts only report IDs, never control keys.

A missing, invalid, stale or exhausted grant returns HTTP 503 before delivery.
Each successful conditional update consumes one unit. Do not retry a provider
call or refund a reservation after a timeout. Even a report storage failure can
leave a charged unit. Reconcile outstanding work before replacing a grant.
Keep the same limit, grant and latest object on rollback. Never restore an
older counter, remove the binding to clear a hold, or roll back to an
unmetered build while the limit is required.

## Develop and release

Install dependencies and use the local emulator from this directory:

```bash
bun install
bun run dev
```

The API is the separate `mlxread-api` Worker declared in `wrangler.jsonc`.
The website Pages project is a different deployment target; publishing either
one does not publish the other. API account operations, deployment and live logs
use the current `cfctl` executable on PATH. The former direct `deploy` and `tail`
package aliases are removed: neither the archived `cfctl wrangler` grammar nor a
raw Wrangler command is a release fallback.

1. Bind the intended account, explicit managed profile, exact source commit and
   `api/wrangler.jsonc`. Check `cfctl version --json`, `cfctl doctor --json` and
   `cfctl auth status <profile> --json`. Require an available credential whose
   profile account equals the intended account; global selection is insufficient.
2. Discover the current operation with
   `cfctl resolve "deploy the mlxread-api Worker" --json`, inspect the returned
   capability with `cfctl catalog show <capability-id> --json`, then load
   `cfctl guide <capability-id> --json`. Use its supported artifact preparation,
   configuration and selectors. A blocked capability stops this release.
3. Follow the guide's bounded reads with explicit `--profile <profile>` and
   `--account <account-id>` plus the required target selectors. Create the
   deployment plan through its exact `cfctl call` command. Review
   `cfctl plans show <operation-id> --json`: source/artifact identity, target,
   bindings, permissions, cost, verification and compensation must agree.
4. After approval of that exact plan, use `cfctl plans approve <operation-id>
   --yes`, `cfctl plans run <operation-id>` and `cfctl plans status <operation-id>`,
   with `--json` for machine consumption. Read back the deployed version and
   bindings through the guide, and check `/health`. Retain the previous version
   for a separately reviewed compensation plan if verification fails.

Keep credentials in cfctl's managed store; do not copy a token into this
repository for routine deployment. Discover log reads separately through
`cfctl resolve` and their guide. A health response is not email or report-delivery
proof; tests which send email require their own authorization.

If the API URL changes, reconcile `API_BASE` in
`website/scripts/pages-worker-entry.js` and `Constants.Report.endpoint` in
`MLXRead/Support/Constants.swift`. Rebuild and release those consumers through
their own gates; never infer that an API deploy updated the website or app.

## Privacy

Debug bundles contain only app/OS/hardware versions, model + permission state,
and recent app-log lines (timings, counts, and error messages) — **never** the
user's selected or spoken text. The app assembles the bundle and shows the user
exactly what it contains before sending.
