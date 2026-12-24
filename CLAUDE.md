# Glass — house conventions

**Observability for the home fleet**: metrics, traces, profiles, logs and
visitor analytics for every app fog runs, in one console. The wire agents
speak is [`docs/ingest-protocol.md`](docs/ingest-protocol.md) and is frozen:
additive changes only, and every change lands in the server, the clients
and the doc in one commit. `spec/fixtures/ingest/` is the conformance kit every client
is tested against.

Rails 8.1 JSON API (`app/`) + React console (`frontend/`) + the agents
(`clients/ruby/`, `clients/node/`, `clients/go/`, `clients/browser/`).
Everything below is enforced by CI (`bin/ci`: rubocop incl.
`rubocop/glass_cops.rb`, `srb tc`, rspec, the gem's minitest suite, the Go
and Node clients' tests, frontend lint/build/test, `bin/design-guard`,
`bin/check-types`) or by review.

## Two databases, two lifecycles

`primary` is configuration: small, precious, backed up. `telemetry` is the
signals: large, append-only, disposable, **excluded from backups**. Models
in `app/models/telemetry/` inherit `TelemetryRecord`; nothing joins across
the two — a telemetry row names its app by `App#telemetry_id` (an integer),
and `Query::Context` is the only translation between slugs and ids, which
also makes it the access boundary.

Telemetry tables are `PARTITION BY RANGE (ts)`, one partition per UTC day.
`Telemetry::Partitions` creates days ahead; retention is dropping a day,
never a `DELETE`. Every table is registered in `Telemetry::Tables` (its
retention and its place in the shed order). The telemetry database has no
schema file (`schema_dump: false`): its migrations are raw SQL in
`db/telemetry_migrate/`, and `db:prepare` migrates it. Column names that
collide with Active Record (`hash`, `transaction`) are spelled around
(`digest`, `txn`).

Senders that speak a standard instead — InfluxDB line protocol
(`IngestInfluxController`, `Ingest::Influx`) and OTLP/HTTP metrics
(`IngestOtlpController`, `Ingest::Otlp`) — are translated, never stored
their own way: their points are folded by `Ingest::Window` into the
`metric` records an agent would have sent, and `Ingest::Receiver.metrics`
writes them as a batch per sending process. Same keys (`IngestGate`), same
builders, same writer. `docs/ingest-standards.md` is what becomes what;
`spec/fixtures/ingest/otlp/` is made by the official protos.

## A unit of work is a spine with facets

A row of `transactions` is a request, a job, an agent's run — and whatever
comes next. `Telemetry::Work` declares each kind: the facets it carries
(groups of columns: `http`, `queue`, `rails`, `outbound`, `ai`,
`experience`), what its `name` means, and the phases that add up to its
duration. A new kind is an entry there, a builder under
`Ingest::Records::Txn` for any facet that is new, and its fields in
`Query::Sources` — not a new table and not a pile of unrelated columns. A
kind nobody declared is kept with its spine. What is one-to-many under a
unit of work is a table of its own that names the trace and span: `spans`,
`logs`, `model_calls` (one row per model call, never sampled, never any
prompt or completion).

## Ingest never depends on the worker

`POST /ingest/v1/batch` (`IngestController`, outside the bearer stack) is
synchronous: parse, insert, answer. It authenticates with an `IngestKey`
(write-only, one app), never a console credential. `Ingest::Batch` turns
records into rows through one builder per type
(`Ingest::Records::*`); a malformed record is counted and skipped, never a
reason to reject the batch. Dictionaries (`SeriesResolver`, `ProfileStore`)
are remembered per process. The reply carries the app's `directives`
(`App#directives`): that is the whole control channel to agents.

## One read path

Every chart, table and list in the console is a `Query::Request` posted to
`/api/v1/query`. The engine compiles it against `Query::Sources` — the only
place a column identifier enters SQL; everything a person typed is a bound
parameter (`Query::Statement`). New signals are a new `Source` entry, not a
new endpoint. A query that cannot be compiled raises `Query::Invalid` with
a sentence written for the person who typed it; `BaseController` renders it
as 422.

Metrics are the exception in shape, not in path: `Query::Metrics` reads the
series dictionary and stitches rollup tiers (`Telemetry::Rollup`) with raw
points. Percentiles come from merged DDSketches (`Telemetry::Sketch`) and
are never averaged; the gem's sketch uses the identical mapping and the two
are pinned together by spec.

Triage (`app/services/triage/`, `/api/v1/triage`, the `triage` MCP tool)
is the read path composed, not a second one: each detector in
`Triage::DETECTORS` asks through `Triage::Scan` → `Query::Runner`, compares
the range with the window before it, and answers findings whose id *is*
their subject — the detail is recomputed, never stored. Evidence is a
closed set of shapes the console draws without knowing the detector (a
chart is a `QuerySpec` the console asks itself), and `Triage::Brief` is the
same detail as Markdown for an agent. A person's answer to a finding is
the one thing kept: a `TriageDismissal` (primary) keyed by that id —
dismissed stays out of the list until it is worse than it was, ignored
stays out for good — and `Triage.report` applies it for the console and
the MCP tool alike. A new kind of problem is a detector and a
`Triage::Kind`, not a new endpoint.

Findings are also read across apps. A detector says what a finding is
about with its app taken out (`Detector#signature` → `Triage::Signature`:
a log message with its ids and numbers shaped away, the error a unit of
work fails with, the model a call fails against, the line a failed deploy
died on); one whose subject is an app's own code has none. `shared`
(`Detectors::Shared`) reads the other detectors' findings, never the
telemetry: the same signature in two apps is one finding, and so is one
that ended elsewhere — said in the window before and not since, deployed
past — or that Devop resolved or fixed in another app
(`Devop::Remedies`, keyed `sig:<32 hex>`, which Glass also sends with
every hand-over and Triage row). Its detail says whether the apps began
together or one after another and what runs under all of them. Signatures
said in other words are placed together by think's embedding model
(`Triage::Kinship`, `triage_signatures`), learned only by
`EmbedSignaturesJob` — nothing a person reads waits on think, and without
it matching is word for word. The model is chosen in Settings › Triage.
`client` is an app running an older copy of a vendored agent: each copy
reports a digest of its own source (`runtime.agent_digest`), compared with
`ClientSource`'s digest of the copy Glass carries.

Errors that something under the apps caused are said once, as that
thing. A `Triage::Disturbance` is a stretch when it was broken, read off
markers like a `Silence` (no table of outages): today fog's shared Postgres
going away, which fog's watcher records and `Fog::Outages` marks
fleet-wide (`fog_postgres_outages`). `Scan#found` measures each finding
whose words its cause makes every app say (the same lost-connection
matcher as fog's Flare, never a refusal) against the disturbances in
range: one with next to none of its rows outside is explained, and out of
the list, `find` and Devop's view alike. A finding about stretches of time
(`Detector#stretches`: `reporting`'s silences) is held against causes that
stop the apps being heard — Glass's own store is that Postgres — and is
explained when each silence began inside one and ended within `RECOVERY`
of it; one that did not come back is the app's, and an outlier of it.
`disturbances` says the outage — a notice when it is like the ones before
it, loud when it is still going, far longer than typical, one of several
in a week, or apps went on failing or stayed quiet after it. A new cause is a `Disturbance::Cause`, the errors it explains,
and where its stretches are read from.

An app that goes quiet is the `reporting` detector's, and "silent" is never
the whole answer: a `Triage::Silence` is read off the processes' own
heartbeats (no table of outages), and the finding says how the app ended
(its last log lines), whether fog saw the container down or only the agent
lost its way here, how full its memory was, and what else happened in the
fleet just then. One still going is `stopped`; one that ended within the
range is `outage`, so the explanation outlives the app coming back. An
app's page asks for that kind alone (`/api/v1/triage?kind=reporting`) and
says it at the top (`pages/app/Quiet`).

## The AI page

`/ai` (`pages/Ai.tsx`, `g i`) is how the models are doing, fleet-wide: one
row a model, how fast it writes and reads (`tokens_per_s`, `prompt_per_s`),
how long its first token takes (streamed calls only — an answer sent whole
has none), where a call's time goes by the server's own account
(`lib/modelCalls.ts` declares the phases and their slots, as `lib/runs.ts`
does a run's), who asks and what for, what fails — and the machine
underneath, from the gateway's gauges (`MACHINE_CHARTS`). It is the read
path and nothing else: `model_calls` through `/api/v1/query`. A call one
app makes of another is told twice, by the asker (why, how long it waited)
and by the answerer (which model, where the time went); a `provider` that
is an app's slug is the asker's telling, and the models are counted from
the answerer's alone. A model keeps one colour down the page, from the
page's own ranking. A gateway says who asked as `@caller` and what a call
cost the machine as a metric (`think.energy`), not as new fields. The demo
has a gateway to build it against (`lib/demo/gateway.rb`).

## The Node client

`clients/node` is the same agent for a long-lived Node process, and the
pieces an agent harness needs: a run as an envelope that is sent when it
finishes (phases, spend, what the person saw), a model call as a record of
its own. TypeScript source with no runtime dependencies and erasable syntax
only, so Node runs it as it is; apps vendor it at `packages/glass` with
`bin/sync-client`. Same discipline as the gem. Its tests are `node --test`,
its types are checked by the console's compiler, and
`spec/services/ingest/node_client_spec.rb` feeds a batch it built to the
real server.

## The agent gem

`clients/ruby` is the canonical source; apps vendor it at
`vendor/gems/glass` with `bin/sync-client`. It follows Flare's discipline
(fog's clients/flare): inert without `GLASS_URL` + `GLASS_API_KEY`, one
background thread, bounded buffers, drop on overflow, never retry into a
dead server, honour 429, stop on 401, rescue everything. Its one runtime
dependency is `vernier` (the gemspec explains why a dependency-free
profiler cannot be right). On Linux it profiles only with the patched
Vernier (`patches/vernier` in github.com/fogapp/common, pinned in the
Gemfile): the published ones abort their host after
a machine stall. It has its own minitest suite and is excluded
from the app's Sorbet run. Glass vendors it by path and observes itself
with a key it keeps rather than one in its environment — fog won't connect
an app to itself: Settings › Apps › Reporting Glass mints it (`SelfReport`,
`AppSetting#self_report_token`), and each process hands it to
`Glass.connect` before its next request or job. A `GLASS_API_KEY` in the
environment wins.

## Agents read through MCP

`/mcp` (`McpController`, outside the bearer stack like `/ingest` and
`/fog`) is stateless Streamable HTTP, a
server per request, an `ApiToken` and never a session. Tools live in
`app/services/mcp/tools/`, one class each on `Mcp::Tools::Base`, and are
appended to `Mcp::Toolbox::ALL` — never inserted, the order is every
client's prompt-cache prefix. A tool is the read path with an agent's
manners, not a second read path: it asks through `Query::Context` and the
query engine, takes times through `Mcp::TimeRange`, answers through
`McpSerializer` (ISO times, rounded numbers, no blanks), and wraps its body
in `answer { }` so a `Query::Invalid` reaches the agent as the sentence
that says what to fix. Every tool only reads today; one that changes
something declares `read_only? = false` and the toolbox keeps it from
read-scoped tokens and guests. The tool names are generated into the
console (`MCP_TOOLS`), and Settings › API tokens must describe each.

A link to one of Glass's pages, pasted into another app, is read through
fog-pages/1: `FogPagesController` (`POST /fog/pages`) and its readers in
`Fog::Pages` (a finding's brief, an app's findings, a monitor), the same
words the MCP tools say.

## Handing an error to Devop

A log line opens beside the list (`pages/logLine/LogSheet`, `?line=app@ts~mark`)
with what Glass has around it, each part a query like any other. An error
or fatal line can be handed to Devop from there (`Devop::Handover`,
`/api/v1/devop/submission`): the server finds the line again through the
read path — so what a person may send is what they may read — and
`Devop::LogReport` says what is sent: the line, the request or job that
wrote it, the lines around it, how often it has been said. Glass keeps
nothing about it: the key is the message's (`log:<app>:<digest>`, the same
message again is the same issue) and Devop holds the rest, read back
through `DevopSerializer` as text. The address and the token
(`DEVOP_URL`, `DEVOP_TOKEN`) are what connecting Devop's `issues` offer on
Glass's Integrations tab in fog injects — submit-only, the one credential
that is not entered in Settings, because fog mints it. A new thing to hand
over is a report beside `LogReport`, not a second client; the console's
half is `components/devop/DevopPanel`.

A Triage finding is the second (`Devop::TriageReport`,
`/api/v1/triage/:id/devop`, the panel in a finding's detail). Devop reads
Triage itself and keeps an issue per finding, so the key is one both sides
work out — `triage:<first 32 hex of SHA-256 of the finding id>`, pinned by
spec in both — and Devop answers it `watched` with the issue it already
keeps: the panel shows that issue and its link, and offers the finding
only when Devop has none open (not read yet, dismissed here — Devop never
reads those — or resolved there). What is sent is the brief and the facts,
worked up over the range the person is looking at.

An incident closes when its condition stops holding (`Monitors::Evaluator`),
when its monitor is turned off (`MonitorRule#close_incident`), or when Devop
resolves the issue it keeps for the alerting-monitor finding:
`CloseResolvedIncidentsJob` asks Devop under the same `triage:` key, since
Devop's read-only token changes nothing here (`Monitors::Close`). Each says
why in `incidents.closed_reason`. A monitor closed that way starts again from
ok, so a condition that still holds opens a new incident.

## Sorbet, enums, controllers, serializers

Every file in `app/` is `# typed: strict`;
closed vocabularies are `T::Enum`s wired with `ApplicationRecord.attribute`
and `ApplicationEnum`; controllers are thin and use `BaseController`'s
`finds`, `paginate`, `render_errors`; the only error envelope is
`{ errors: [...] }`; every JSON shape lives in `app/serializers/`; the
console's closed vocabularies are generated into
`frontend/src/types/generated.ts` by `bin/rails glass:types`.

## Frontend

`frontend/CLAUDE.md` has the non-negotiables. The scope bar (app, time
range, live) is URL state every page obeys (`lib/scope.tsx`); charts are
`components/charts/*` on tokens from `src/index.css` (categorical series
slots are fixed and validated — an app keeps its slot); every number on
screen should lead to the rows behind it.

## Configuration belongs in the UI

Credentials (ntfy, fog) are entered in Settings, `encrypts`-ed, never
serialized back. What fog mints is not: Devop's, think's and Horn's
(`HORN_URL`, `HORN_TOKEN`, from connecting Horn's `notify` offer) arrive in
the environment. A monitor that notifies tells Horn when it is connected
(`Notifier`, `HornClient`), by the signals `fog.yaml` declares under that
want; ntfy is where a push goes without Horn, or when Horn didn't take it. Agent behaviour is set per app in Settings › Apps and
delivered as directives — never by env var in the reporting app. Env vars
are for what fog must inject to boot.

## Deployment

fog-managed git app (`glass.fog.yaml`; `fog.yaml` carries the
getting-started text). Migrations run in the release phase only; `/up` is
unauthenticated; small state in the managed `storage` volume; telemetry in
Postgres under the disk budget.

## Local development

```bash
docker compose up -d db          # Postgres on 5438
bin/setup --skip-server          # gems, frontend packages, db:prepare (both databases); --demo also runs glass:demo
bin/rails glass:demo             # a pretend fleet to look at (DAYS=7 by default)
bin/dev                          # API on 3004 + console on 5175 (proxies /api to 3004); Ctrl-C stops both
bin/ci                           # everything CI runs
```
