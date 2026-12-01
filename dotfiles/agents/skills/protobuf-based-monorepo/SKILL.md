---
name: protobuf-based-monorepo
description: "Design and maintain polyglot protobuf monorepos with feature-owned files and services, standard RPC and validation libraries, proven Workers integration, compatible migrations, per-language generated bindings, mise, and hk."
---

# Protobuf-based monorepo

This is a structural pattern, not one project's history. It generalizes what
worked in a production monorepo (a Rust server, a SwiftUI client, a Svelte
client, protobuf as the contract between them) into a template for starting a
*new* project in the same shape. Where a concrete choice from that project is
cited as an example, it is labeled as such — copy the pattern, not necessarily
the language or library.

Use this pattern when: one server owns domain logic, two or more native clients
need to talk to it over a stable wire contract, and you want each language's own
build tooling (Cargo, SwiftPM, pnpm/Vite, …) rather than a second hermetic
dependency graph layered on top.

## Package layout

One directory per package under `packages/`, regardless of language. The repo
root holds only repo-wide orchestration config — a root `mise.toml`, a root
`hk.pkl`, editor/format config (`.editorconfig`, `.typos.toml`) — never product
code.

```text
packages/
  <name>-proto/              schema package — source of truth, buf config, no product code
  <name>-proto-<lang>/       one per consuming language — generated bindings + one hand-written entrypoint
  <name>-server/             the backend owning domain logic
  <name>-<client>/           one per native client (iOS, web, …)
docs/
  architecture.md            the mechanism
  adr/                       the why, one file per decision
```

Every product package owns its own dependency manifest, lockfile, `mise.toml`,
and `hk.pkl`. There is no root Cargo workspace and no root pnpm workspace —
packages link to each other by relative path (`path = "../foo"`, `link:../foo`,
local SwiftPM path dependency), and the schema package is the one exception: it
has no manifest or lockfile of its own, because there is nothing to install — it
is `.proto` files plus codegen config.

```mermaid
flowchart TD
    P[proto package<br/>.proto + buf config] -->|generate| B1[binding package: lang A]
    P -->|generate| B2[binding package: lang B]
    P -->|generate| B3[binding package: lang C]
    B1 -->|path dep| S[server]
    B2 -->|link/path dep| W[web client]
    B3 -->|path dep| N[native client]
    S <-->|RPC| W
    S <-->|RPC| N
```

## The protobuf-contract pattern

The schema package (e.g. `sophia-proto`) holds `.proto` files and codegen config
and nothing else derived. Generation covers every consuming language. Each
binding package can own its generator configuration while reading the same
schema source. Generated output goes into a directory that is:

- **always the same name** across every binding package (pick one, e.g.
  `generated`; avoid a name that collides with a language keyword — `gen` is
  reserved in Rust 2024, which is why the sophia project uses `generated`),
- **gitignored**, and
- **wiped and rewritten on every generation run** (`clean: true` or equivalent)
  — a hand-edit inside it is silently destroyed on the next run.

Each binding package has **exactly one hand-written file** that wraps the
generated tree and re-exports it under the stable import path consumers actually
use. This is the seam that lets the generator's raw output be replaced without
touching consumers:

| Language | Hand-written entrypoint | Pattern |
| --- | --- | --- |
| Rust | `src/lib.rs` | `include!`s the generated modules, preserves versioned feature namespaces under stable imports. Crate name and `[lib] name` MAY differ — document which one consumers actually import. |
| TypeScript | `src/index.ts` | `export * from` each generated file; package ships source directly via its `exports` map rather than a compiled `dist/`. |
| Swift | `Package.swift` | If the SwiftPM target's `path` points straight at the generated directory, there is no separate re-export file — the generated code *is* the module, and consumers see the generator's own type names. |

Wire every consuming package's `build` task to depend on the schema package's
`generate` task, so a clean checkout materializes bindings before anything
compiles. Pin each binding package's runtime support library (protobuf runtime,
RPC runtime) to the exact version the codegen plugin targets — a
generator/runtime version skew is a common, confusing failure mode. Run a
schema-compatibility check (e.g. `buf breaking`) against the trunk branch in CI:
an old client build in the field will keep talking to a new server, so breaking
the wire contract is worse than breaking a compile.

**Recommended, not required:** constrain every RPC to one of two shapes — unary
request/response for commands, and at most one server-streaming "watch" RPC per
state a client needs to follow live. No client-streaming, no bidirectional
streams. This keeps every client's transport code identical in shape and avoids
the reconnect/resume complexity bidi streaming invites.

## Design contracts by feature before adding methods

Define an ownership map first: feature, state owner, methods, callers, credentials,
and public routes. Group a feature's reads and writes in the same service. Avoid
catch-all `IngestService`, `QueryService`, `InputService`, or `OutputService`
boundaries. Those names describe traffic direction, not a stable domain owner.
A feature's ordinary reads belong with that feature; a distinct Analytics service
can own cross-feature history, trends, and derived analysis.

For example, a CI product can have Fast Lane, Native CI, BYO CI, Reports, and
Analytics services. A private Execution service can own script execution without
owning run state. These are examples, not mandatory services for other products.
Do not create a service for every screen, table, HTTP verb, or external provider.
A shared process can implement several feature services. Split deployments only
when ownership, isolation, scaling, or operational requirements justify it.

### Protobuf packages, files, and imports

Use a versioned package per feature, such as `product.reports.v1`, with a matching
path. Keep service definitions, method-specific envelopes, and feature-owned
models together while the feature is small. Split a large feature into cohesive
files within that same package, not a new package per message:

```text
proto/product/
  reports/v1/
    reports.proto          ReportsService and its method request/response messages
    report.proto           report models shared by this feature's methods
    upload.proto           upload models, if large enough to need their own file
  analytics/v1/
    analytics.proto        AnalyticsService and its method request/response messages
  common/v1/
    repository.proto       only if consumers need the same repository identity contract
```

File size alone is not the boundary. Keep a method's request and response with
its service unless a real cohesive group requires another file. Give each
ordinary method its own `MethodRequest` and `MethodResponse`, including dedicated
empty messages when they may grow. Do not reuse a resource model as the RPC
request or use one generic response envelope for unrelated methods.

A message belongs to the feature that owns its meaning and evolution. Import
that public contract when another feature needs the same concept. Extract a
shared package only for concepts with the same semantics, validation, ownership,
and compatibility needs across consumers. Similar fields do not prove a shared
concept. Avoid a growing `common.proto`, duplicated authoritative models, cyclic
imports, and dependencies on another feature's method-specific envelopes. Keep
shared model dependencies small and directional. Use standard well-known types
for timestamps, durations, and other matching semantics instead of inventing
local equivalents. Preserve language namespaces in binding entrypoints; do not
flatten all feature messages into one namespace with colliding names.

Do not mirror database tables or an external provider's full payload schema into
the public API. An integration library verifies and parses provider-native data,
then maps it into provider-neutral feature inputs. For signed webhooks, verify
original bytes before parsing or effects. Keep parsing independent of platform
request types. A GitHub webhook does not require a public GitHub protobuf service.

## Use standard libraries and reuse proven runtime support

Use established protobuf generators, Connect client/server runtimes, HTTP mapping
conventions, and schema-validation libraries before writing custom equivalents.
Generated messages alone do not supply an RPC transport. Do not build a second
hand-written method registry, client codec, error format, or validation convention
when the selected ecosystem already supplies it. Share pure integration and auth
code as libraries where needed; sharing code does not require another network
service or shared access to production credentials.

Select one compatible protobuf runtime, RPC runtime, and generator family per
language. Pin their versions together. Do not add a second incompatible message
runtime solely to obtain validation or one adapter. For Rust, evaluate the
existing Buffa, Connect, and Protovalidate ecosystem before writing equivalents.

### Reuse the proven Workers implementation; do not repeat the initial PoC

The project owner confirms that cloud-ci's existing protobuf API code works on
Cloudflare Workers (2026-11-23). Use that implementation as a proven reference,
not an open feasibility question. Older design documents can still call runtime
support unverified; that historical label does not override the owner's result.

For a new Workers project, reuse the known working integration, dependency and
feature versions, code-generation options, request/response adaptation, and
principal propagation from the working source and lockfiles. Relevant reference
paths are `packages/cloud-ci-proto-rust/{Cargo.toml,Cargo.lock,buf.gen.yaml}`,
`packages/cloud-ci-worker/{Cargo.toml,Cargo.lock}`, and the Worker transport and
service handlers. The inspected binding manifest declares Buffa and Buffa types
0.9.2 with JSON support; the lockfiles establish resolved versions. Do not treat
that manifest range as a complete exact-version support matrix.

Run a normal integration smoke check in the new project. Do not schedule another
broad Workers feasibility spike for the same supported setup. Repeat only the
proof affected by a material change: a different runtime or generator, changed
dependency features/versions, hosting target, streaming mode, HTTP mapping, or
authentication boundary. A working custom transport does not by itself prove an
unrelated replacement library, and native Tower support alone does not prove a
new Workers adapter. Verify only the changed assumptions.

For those changes, exercise generated clients through the actual hosting
boundary, required binary/JSON encoding, structured errors, metadata, principal
propagation, and required streaming. Include supported released clients and
private invocation paths when replacing a transport. If a replacement fails,
retain the working transport and continue independent feature-boundary work.
After a proved replacement and caller migration, remove replaced custom code;
do not keep two permanent conventions.

### Validation belongs in the contract, authority does not

Declare shared identifier, presence, length, range, and cross-field constraints
with `buf.validate` / Protovalidate when supported. Prefer standard constraints;
use CEL only for rules they cannot express clearly. Compile or check constraints
during generation/build. Validate decoded requests at service entry before any
effect; return structured `InvalidArgument` field violations. Client validation
can improve feedback but never replaces server validation.

Authorization, resource existence, revocation, ownership, and legal state
transitions remain application checks. A shared verifier can establish immutable
credential claims, but the state owner must enforce current authority. Never let
public headers impersonate a trusted internal principal.

### Protobuf is not every HTTP protocol

Use `/<fully-qualified-service>/<Method>` for Connect. Package versions already
identify the API version; do not add an `/api/v1` tree without a distinct need.
Treat service prefixes as routing and authentication policy boundaries.

Use `google.api.http` bindings and `google.api.HttpBody` when a typed operation
must also return a raw browser resource. An annotation does not implement HTTP
mapping. Verify path/query mapping, raw bytes and content type, GET/HEAD, cache
and conditional behavior, and errors in the actual adapter. A normal Connect
call still uses Connect encoding. `BytesValue` does not mean a raw HTTP body.

Keep bulk transfers, static report sites, range requests, and protocols such as
OCI on their appropriate HTTP paths. Typed RPC can control a transfer without
buffering all content in a protobuf message. Preserve content-origin isolation
for untrusted HTML. Review route, gateway, Access/WAF, and authorization policy
when service paths change; a blanket machine-access bypass is not sufficient.

## Compatibility is wider than protobuf wire compatibility

Run Buf STANDARD lint, formatting checks, and mandatory breaking checks against
an available trunk baseline in CI. Do not cache a breaking result against a
moving branch. Prefer FILE-level compatibility for public generated APIs unless
an explicit policy selects otherwise; WIRE_JSON alone does not protect all
file, symbol, and generated-import consumers. Keep exceptions narrow and
justified. Do not impose unary-only lint rules without assessing real streaming
requirements.

Service/package names, method paths, generated imports, HTTP behavior, credentials,
and policy are contracts too. Moving an RPC to a new feature service is not an
additive rename for an installed client, even when its messages are unchanged.
Before migration, inventory each method, caller, released supported version,
issuer/auth checks, route, and retirement rule. Unknown client inventory is not
permission to break clients.

Add feature contracts, migrate maintained callers, and preserve supported public
routes with thin compatibility adapters into the same feature implementation.
Adapters must preserve verified principals and authorization, not introduce a
second state owner. Remove them only under an explicit support/retirement policy
with released-client migration evidence. Distinguish this temporary external
compatibility from permanent duplicate internal transport implementations.

Keep one writer per authoritative entity through extraction. Inputs enqueue
observations; the owner re-reads current state and decides. If a process boundary
is needed, publish versioned facts with stable event IDs, sufficient consumer
data, and revisions where ordering matters. Define duplicate handling. Do not
replace local ownership with routine cross-service state reads or let composition
services write source-feature state. A cutover must fence old credentials,
callbacks, and writers before new authority starts.

## Contract design acceptance checklist

Before adding the first substantial feature, verify:

- Each method has a feature owner, caller, auth boundary, and method-specific
  request/response. Files and imports follow domain ownership, not traffic direction.
- Shared messages have shared semantics; provider payloads stay in integration code.
- Reuse the proven runtime setup and smoke-check the integration. Prove only
  changed runtime assumptions, including errors, auth context, and streaming.
- Schema validation works at the server boundary and is distinct from authorization.
- Raw HTTP paths implement their declared semantics; annotations alone are not proof.
- Lint, format, and breaking checks actually run in CI, not just exist as tasks.
- Migration covers released clients, route policy, and single-writer authority.

These lessons come from cloud-ci's API redesign plans, reviewed 2026-11-23:
`docs/design/api-contracts.md` and `docs/design/scale-architecture.md`. The feature
boundaries are plans, not a claim that the full migration is deployed. Workers
compatibility of the existing implementation is confirmed by the project owner
on the same date. The file-splitting guidance generalizes the ownership decisions.

## mise: monorepo task orchestration

Root `mise.toml` sets `monorepo_root = true` and
`config_roots = ["packages/*"]` under `[monorepo]`, so mise discovers every
package's own `mise.toml`. The root composes standard workflows by declaring
`depends` on namespaced package tasks — it does not reimplement package logic:

```toml
[tasks.build]
depends = ["//packages/<name>-proto:build", "//packages/<name>-server:build", "//packages/<name>-web:build"]
```

Host-conditional packages (an Xcode-only client, say) are added via a templated
`run` block guarded on `os()`, so the same root task works on a CI runner that
cannot build them.

Standard task names per package: `build`, `check`, `fix`, and where applicable
`test`, `dev`. **`check` composes whatever validation that specific package
actually needs — do not assume it uniformly depends on `test`.** A schema-only
or type-check-only package with no test suite wires `check` to depend on
`build`; a package with a real test suite wires `check` to depend on `test`; a
package with a separate type-checker (e.g. `svelte-check`/`tsc` alongside a test
runner) wires `check` to depend on both `test` and its own `typecheck` task.
Look at what the package actually has before writing its `check` task, not what
a sibling package has.

Every generated-binding package's `build`/`check`/`fix` depends on the schema
package's `generate` task (directly, or transitively through its own `build`).
Force regeneration by name: `mise run //packages/<name>-proto:generate`.

Each package declares a tracked dependency provider (`[deps.cargo]`,
`[deps.pnpm]`, `[deps.swiftpm]`, …) with `auto = true`, so
`cargo fetch`/`pnpm install --frozen-lockfile`/ `swift package resolve` runs
automatically when that package's manifest or lockfile changes — contributors
never run an install command by hand.

Namespaced invocation works from anywhere
(`mise run //packages/<name>-web:check`); the unqualified form works from inside
a package directory (`mise run :build`).

Pin every tool a task invokes in that package's own `[tools]` block, with a root
`mise.lock`. **Never invoke a tool that isn't pinned** — add the pin to the
package that owns the task, so local runs and CI agree.

## hk: lint/format composition

Root `hk.pkl` sets `subprojects = List("packages/*")`, which merges every
package's own `hk.pkl` linters into repository-wide git hooks while keeping each
package's hooks independently runnable (`hk check --all` inside just that
package directory still works). The root owns only generic, language-agnostic
steps — formatting TOML, catching merge conflicts and private keys, linting CI
workflow files, catching mixed line endings, spell-checking.

Each package owns its own language-specific `linters` mapping of named `Step`s
(formatter, linter), wired into `check`, `pre-commit`, and `fix` hooks.
Conventions worth keeping, none of them universal:

- exclude the generated-bindings directory from every linter in a binding
  package — it's regenerated, not hand-maintained, and different generators
  produce line lengths/patterns linters shouldn't fight;
- there's no single required naming convention for custom step ids (hyphenated
  vs. underscored) — pick one and stay consistent within a package, and check
  the package's own `hk.pkl` rather than assuming another package's spelling;
- `pre-commit` MAY auto-fix with `fix = true` and `stash = "git"` (stash
  unstaged changes so the fixer only sees staged content) — decide this per
  package based on whether its formatter is safe to run unattended on a commit.
- never call the underlying linter/formatter binary directly if the package
  wraps it in a task runner (e.g. a bundled `vp`/build-tool CLI) — go through
  that wrapper, so its project config is actually applied.

## Server package

Start with one server package when that fits the product. Keep feature ownership
explicit inside it; a service does not require a separate deployment. The server
owns domain logic end-to-end: reconciling/deriving state, talking to
whatever external systems the product integrates with, and serving the RPC
contract generated by the schema package. Conventions worth keeping from a Rust
example of this shape:

- forbid unsafe code and ban `unwrap`/`expect`/`panic`/`todo` at the lint level
  if the language supports it, so failure paths are typed, not process-crashing;
- put every external-system integration behind one trait/interface so protocol
  quirks never leak into core logic, and so a new integration is additive, not a
  core-logic change;
- if the server's job is literally "converge state toward a goal" (a
  reconciler), keep the event-driven and state-driven halves separate: inputs
  only enqueue *which* thing needs attention, never *what to do about it* — a
  component reads full current state and decides, every time, so restarts,
  duplicate events, and reordered events are all harmless by construction;
- a server-streaming "watch" RPC should send a full snapshot on every
  (re)connect, then deltas — no resume protocol. This is simpler to implement
  correctly than resumable streaming and is what makes "client reconnected" and
  "client started cold" the same code path;
- prefer inline `#[cfg(test)] mod tests` (or the language's equivalent)
  colocated with the code under test over a separate integration-test tree,
  unless a test genuinely needs to exercise multiple packages together;
- if a test needs real external hardware/services, gate it out of the default
  test run by name or attribute, and say so in the test itself — don't let CI
  depend on hardware it doesn't have.

## Native clients

**Split logic from the platform's heavyweight UI toolchain when that toolchain
requires an IDE the CLI can't provide.** A SwiftUI client built on Apple
platforms is the clearest case: put everything that doesn't import `SwiftUI`
(state model, sync/reducer logic, geometry, caching, the outbound write queue)
into a plain library target that builds and tests with the bare command-line
toolchain (`swift build`/`swift test`), and keep SwiftUI views in a separate
target that only the generated IDE project compiles. Confine any single-purpose,
IDE-only framework import (ARKit, RealityKit, a platform's weather/maps kit) to
the one view file that needs it, so adding a feature there can never silently
break the headless test run.

**Generate the IDE project file from a declarative spec, and gitignore the
generated project.** (Example: XcodeGen's `project.yml` → `.xcodeproj`.)
Regenerate after adding a source file or editing the spec — a new file added
straight to the filesystem is invisible to the IDE until then. Explicitly
declare anything the generator would otherwise auto-create and put in a
gitignored, per-developer location (build schemes are the classic case).

**State-stream consumption is symmetric across every client:** open the
server-streaming RPC, render the snapshot, apply deltas through a pure reducer,
and on any transport failure, tear down and reopen — re-fetching a fresh
snapshot rather than attempting to resume. Treat foregrounding/network-change
the same as a cold start; on mobile in particular, the OS killing your socket in
the background is not an edge case, it's the common path.

**An offline write queue stores desired values, not actions**, and has no expiry
by default — a queued "set brightness to 50%" replays as "set brightness to 50%"
whenever connectivity returns, never as a replayed button tap. Give any
optimistic local overlay an explicit rule for when the server's authoritative
state supersedes it (e.g., a monotonic revision/watermark the write carries and
the overlay releases once the stream's revision has passed it).

## Web client

Don't assume a router, a CSS framework, or a 3D rendering library are required —
add each only when an actual product need appears. A single-view or few-view app
can switch views with local component state instead of a router; a small,
explicit CSS custom-property vocabulary can stand in for a design-system
dependency; hand-rolled SVG/canvas can stand in for a 3D library when the
content really is 2D. If the client does grow enough views to need real routing,
that's an architectural addition — add a router deliberately and document the
route table, rather than letting ad hoc view-switching state sprawl.

Keep one reactive store as the single source of transport-derived state, fed by
a pure reducer function that folds each stream message into it — the reducer
should be unit-testable with zero DOM/framework dependencies. Mirror the same
reducer shape across every client language so a contributor who understands one
understands the others.

## Documentation

- `README.md` — what the system is, the shape-of-the-system table, and the
  handful of commands to get running. Tables over prose for choices made.
- `docs/architecture.md` — the *mechanism*: how the pieces fit together, state
  model, the core loop, integration/extension boundary. Diagram the system
  shape; tabulate any status/state enum.
- `docs/adr/NNNN-kebab-title.md` — the *why* behind each major decision, one
  file per decision, a fixed template (Status, Date, Context, Decision,
  Consequences, and what would reverse it). Record superseding in a later ADR's
  Status line, never by deleting the old one.
- `docs/roadmap.md` (optional) — phased plan ordered by risk, not feature
  appeal.
- A domain-reference doc (optional) — per-integration/per-subsystem notes, each
  claim dated and sourced, anything unverified against the real thing explicitly
  marked so.
- `AGENTS.md` at the repo root — the commands and the non-negotiable invariants
  a contributor (human or agent) must not violate. State invariants as
  consequences ("if you do X, Y breaks"), not style preferences.

## Bootstrap checklist for a new project in this shape

1. Map feature ownership, callers, authentication, and routes. Reuse the proven
   runtime setup; prove only changed assumptions. Create the schema package:
   `.proto` files, lint/breaking config, codegen config targeting one
   `generated`-named, gitignored output directory per consuming language's
   sibling package.
2. Create one binding package per consuming language. Write its single
   entrypoint file before generating anything, wire its `build` to depend on the
   schema package's `generate` task.
3. Root `mise.toml`: `monorepo_root = true`, and
   `config_roots = ["packages/*"]` under `[monorepo]`;
   compose `build`/ `check`/`fix`/`test`/`dev` over the packages that exist so
   far.
4. Root `hk.pkl`: `subprojects = List("packages/*")`, plus whatever repo-wide,
   language-agnostic steps you want everywhere.
5. Create the server package: depend on your own-language binding package,
   implement the integration boundary trait/interface, wire up the RPC service
   implementations, add its `mise.toml`/`hk.pkl`.
6. Create each native client package: depend on its language's binding package,
   apply the logic/UI split if its platform needs one, wire its
   `mise.toml`/`hk.pkl`.
7. Wire CI: a cross-platform job (build + check on the portable packages), a
   schema compatibility job (breaking-change check against trunk), and one job
   per platform-constrained client (e.g. an Xcode client needs a macOS runner).
8. Write `docs/architecture.md` and the first ADR (why this stack) before
   writing much product code — it's cheaper to write down the shape while you're
   deciding it than to reconstruct it later.

## Worked example

The sophia project (a local-first home-automation server) follows this pattern
with: a Rust server (`sophia-server`) using `buffa`/`connectrpc` over the
generated bindings, a schema package (`sophia-proto`) using `buf` with remote
BSR plugins, three binding packages (`sophia-proto-rust`,
`sophia-proto-typescript`, `sophia-proto-swift`), a SwiftUI client split into a
headless `SophiaKit` library and an XcodeGen-generated app shell, and a Svelte 5
web client driven by a Vite-based task runner (`vp`). Its `docs/architecture.md`
and `docs/adr/` are worth reading as a concrete instance of the documentation
conventions above — but its specific dependency versions, module names, and
domain invariants (desired-state reconciliation, confirmation tiers) are that
project's choices, not part of this pattern.
