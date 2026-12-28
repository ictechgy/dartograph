/// 에이전트가 dartograph의 근거를 요청된 변경에 활용하도록 안내한다.
const agentSkillMarkdown = '''---
name: dartograph
description: >
  Query dartograph's whole-repo dependency and reachability graph for
  Dart/Flutter questions: unreachable or dead code, callers of or
  dependents on a declaration, what breaks if a signature changes, which
  implementation ships behind conditional exports, retention reasons, or
  file/package dependencies. Prefer it over grep for graph questions;
  not for formatting-only or unrelated edits.
---

# dartograph

Use the smallest query that answers the user's task. Follow the user's requested
scope and existing approvals; this skill does not add a separate approval step.
If invocation details are unclear, inspect `dartograph --help`.

- One declaration: `dartograph query <name-or-id> <package-root>`.
- Several declarations: `dartograph query --batch <requests.json> <package-root>`.
  Requests are a JSON array of 1–1000 non-empty strings, at most 1 MiB.
  Read every result; a batch exit 64 can mean a partial notFound.
- Existing findings: use `--baseline <file>` with query when that baseline applies.
- Two prepared checkouts: `dartograph compare <before-root> <after-root>`.
  Match SDK, dependencies and build configuration; compare does not prepare them.
  A removed reference on a prior path is observed evidence, not proof of one cause.
- Impact of pending changes: `dartograph affected <git-ref> <package-root>`
  lists the libraries changed since that revision and their transitive
  dependents with dependency-path evidence. It observes at library level;
  an unlisted declaration is not proven unaffected.
- Pre-change impact, deeper: `dartograph impact --since <ref>|--changed <json>|--symbol <id>`
  reports changed symbols, every symbol that transitively uses them with a
  shortest usage path, call sites into changed declarations, related test
  libraries, a risk score with factors, and a `coverage` block of what
  inspecting changed files alone would miss. Prefer it before an edit.
  `--format test-list` emits only the affected test paths, one per line —
  feed it to `dart test` (guard the empty list; bare `dart test` runs all).
- Pubspec hygiene: `dartograph deps <package-root>` audits declared
  dependencies against observed `package:` imports — unused, unused dev,
  dev-from-lib, undeclared. Tool contracts (executables, build.yaml,
  analysis_options) count as used; findings are a review list, not deletions.
- Duplicated blocks: `dartograph dup <package-root>` reports token-structural
  matches as review candidates only — never a merge or deletion instruction.
- Finding kinds: `dead`, `deps`, and `dup` accept `--kinds <csv>` to narrow
  which finding kinds are reported; graph and fingerprints are unchanged.
  `runtime --kinds` narrows fact categories and `runtime --statuses`
  narrows verdict sections; both narrow only the reported lists.
- Pub workspaces: `--workspace` aggregates the root pubspec's `workspace:`
  members into one graph — member sources keep package-level retention and
  `deps` audits each package against its own pubspec (`manifest` on each
  finding). Opt-in only; member `dartograph.yaml` files are ignored.
- Standalone apps: `dartograph dead --closed-app <package-root>` drops
  public-API retention so unreachable exported declarations are reported.
  Pair baselines with `baseline --write --closed-app`. Never use it on a
  published library — its public API has consumers the graph cannot see.
- Tool integration: `dartograph mcp` serves Model Context Protocol tools on
  stdio. Prefer the single entry point `dartograph_explore` — pass
  packageRoot plus one question shape (symbol/batch, impactSymbol/
  since/changed, or command) and it routes internally. The narrower tools
  (`impact_query`, `dependency_query`, `verify_run` including `deps`,
  `dup`, and `closedApp`, plus read-only `runtime_query` static detection)
  remain available; the server also exposes
  `dartograph://usage|skill|config` resources and
  `impact-precheck`/`dead-code-review`/`dependency-audit`/`duplication-review`
  prompts; it reuses the same analysis paths and modifies nothing.
- Agent wiring: `dartograph setup [--target <claude|cursor|codex|opencode>]`
  prints (or `--install <root>` installs) the target's MCP config; claude also
  gets a PostToolUse impact hook and a managed `CLAUDE.md`/`AGENTS.md`
  routing block. `--uninstall` removes only the dartograph entries. It
  merges into existing config, never overwrites other keys, and involves
  no paid service, login, or telemetry.
- Traceable runs: add `--record <dir>` to an analysis command to append one
  JSON line per run to `<dir>/ledger.jsonl` (command, exit code, observed Git
  HEAD, input flags, reported problem ids); existing lines are never rewritten.
  `dartograph history --ledger <dir> [--commit <sha>]` reads it back.
  `--env`/`--dart-define` values are never recorded.
- Cross-language facts: use `dartograph bridges --format json <package-root>`
  and the project's existing isthmus workflow when the task crosses native code;
  use `dartograph schema --format json <package-root>` when it crosses into a
  SQL schema (isthmus persistence join with schemagraph facts).

Read status, `limitations`, location and reachability together. `notFound`
means absence from the graph, not verified dead code; `ambiguous` requires
disambiguation. A state is not a deletion verdict. Empty limitations do not prove safety.
`publicApi`, `overrideContract` and `jsonProtocol` (a `toJson()` that
`jsonEncode` calls by name) explain conservative retention;
`inlineIgnore` records a repository author's `// dartograph:ignore` directive
heading a declaration and must be respected like a baseline;
`suppressedByBaseline: true` records a team decision and must be respected.
Dart main functions may be multiple. Confirm the actual build target.
Without `dartograph.yaml` `entry_points`, other mains stay conservative roots;
declaring entry_points narrows retention to the mains it lists. Generated
sources, conditional imports, dynamic calls and unmatched string routes can
limit the evidence.
When generated or vendored Dart source lives in a local path dependency, add
its package root to `source_packages`; this is opt-in and must stay inside the
project. Do not crawl an external pub cache or infer package roots.

Reuse evidence for an unchanged snapshot. After an authorized change, run
validation appropriate to its risk and report the result plus unresolved limits.
Do not repeat full analysis for each symbol or broaden a routine task into a
whole-project audit. Never infer permission to delete from an analysis result.
''';
