#!/usr/bin/env bash
# 빌드된 실행 파일이 공개 종료 코드 계약을 지키는지 검증한다.
# 명령 출력은 전부 버린다 — 이 스크립트는 exit-code 계약만 검증하고
# 메시지 내용 계약은 test/cli/의 단위 테스트가 담당한다.

set -uo pipefail

cd "$(dirname "$0")/.."

TEMPORARY_DIRECTORY="$(mktemp -d "${TMPDIR:-/tmp}/dartograph-cli-contract.XXXXXX")"
trap 'rm -rf "$TEMPORARY_DIRECTORY"' EXIT

BINARY="${1:-$TEMPORARY_DIRECTORY/dartograph}"
if [[ $# -eq 0 ]]; then
  dart compile exe bin/dartograph.dart -o "$BINARY" >/dev/null
fi

if [[ ! -x "$BINARY" ]]; then
  echo "Executable not found: $BINARY" >&2
  exit 2
fi

FAILURES=0

expect_status() {
  local expected="$1"
  local description="$2"
  shift 2

  "$BINARY" "$@" >/dev/null 2>&1
  local actual=$?
  if [[ "$actual" -eq "$expected" ]]; then
    printf '  ok    %-3s %s\n' "$actual" "$description"
  else
    printf '  FAIL  %-3s %s (expected %s)\n' "$actual" "$description" "$expected"
    FAILURES=$((FAILURES + 1))
  fi
}

echo "CLI contract: $BINARY"
expect_status 0 "no arguments"
expect_status 0 "help" --help
expect_status 0 "short help" -h
expect_status 0 "version" --version
expect_status 1 "findings" dead --format json fixtures/false_positive_corpus
expect_status 0 "cycles report" cycles fixtures/phase5_contract
expect_status 1 "cycles strict findings" cycles --strict fixtures/phase5_contract
expect_status 1 "cycles trailing strict" cycles fixtures/phase5_contract --strict
  expect_status 0 "rules report" rules --config fixtures/phase5_contract/layers.yaml fixtures/phase5_contract
  expect_status 1 "rules strict findings" rules --config fixtures/phase5_contract/layers.yaml --strict fixtures/phase5_contract
  expect_status 0 "cycles format text" cycles --format text fixtures/phase5_contract
  expect_status 0 "cycles format sarif" cycles --format sarif fixtures/phase5_contract
  expect_status 1 "cycles format sarif strict" cycles --format sarif --strict fixtures/phase5_contract
  expect_status 64 "cycles unknown format" cycles --format xml fixtures/phase5_contract
  expect_status 1 "cycles strict file level" cycles --strict --level file fixtures/phase5_contract
  expect_status 0 "cycles explain file level" cycles --level file --explain project:lib/a.dart fixtures/phase5_contract
  expect_status 64 "cycles unknown level" cycles --level module fixtures/phase5_contract
  expect_status 64 "cycles explain with sarif" cycles --explain project:lib/a.dart::a --format sarif fixtures/phase5_contract
  expect_status 0 "rules format text" rules --config fixtures/phase5_contract/layers.yaml --format text fixtures/phase5_contract
  expect_status 0 "rules format sarif" rules --config fixtures/phase5_contract/layers.yaml --format sarif fixtures/phase5_contract
  expect_status 0 "metrics format text" metrics --format text fixtures/phase5_contract
  expect_status 0 "metrics format sarif" metrics --format sarif fixtures/phase5_contract
  expect_status 64 "metrics unknown format" metrics --format yaml fixtures/phase5_contract
  expect_status 0 "cycles explain" cycles --explain project:lib/a.dart::a fixtures/phase5_contract
  expect_status 64 "cycles explain unknown" cycles --explain project:lib/missing.dart fixtures/phase5_contract
  expect_status 64 "cycles explain with strict" cycles --explain project:lib/a.dart::a --strict fixtures/phase5_contract
  expect_status 0 "rules explain" rules --config fixtures/phase5_contract/layers.yaml --explain project:lib/a.dart::a fixtures/phase5_contract
  expect_status 64 "rules explain unknown" rules --config fixtures/phase5_contract/layers.yaml --explain project:lib/missing.dart fixtures/phase5_contract
expect_status 0 "metrics report" metrics fixtures/phase5_contract
expect_status 1 "metrics strict findings" metrics --strict fixtures/phase5_contract
expect_status 1 "metrics trailing strict" metrics fixtures/phase5_contract --strict
expect_status 2 "analysis failure" dead --format json fixtures/does-not-exist
expect_status 64 "usage error" no-such-command
  expect_status 0 "batch query" query --batch fixtures/phase5_contract/query_batch.json fixtures/phase5_contract
  expect_status 64 "batch query partial miss" query --batch fixtures/phase5_contract/query_batch_missing.json fixtures/phase5_contract
  expect_status 0 "query depth" query a --depth 2 fixtures/phase5_contract
  expect_status 0 "query limit" query a --limit 1 fixtures/phase5_contract
  expect_status 64 "query depth below one" query a --depth 0 fixtures/phase5_contract
  expect_status 64 "query limit missing value" query a --limit fixtures/phase5_contract
  expect_status 0 "query with source" query a --with-source fixtures/phase5_contract
  expect_status 0 "query with source context" query a --with-source --source-context 1 fixtures/phase5_contract
  expect_status 64 "query source context without source" query a --source-context 1 fixtures/phase5_contract
  expect_status 64 "query duplicate with source" query a --with-source --with-source fixtures/phase5_contract
expect_status 0 "graph comparison" compare fixtures/phase5_contract fixtures/phase5_contract
expect_status 0 "compare format text" compare --format text fixtures/phase5_contract fixtures/phase5_contract
expect_status 0 "compare format sarif" compare --format sarif fixtures/phase5_contract fixtures/phase5_contract
expect_status 64 "compare unknown format" compare --format xml fixtures/phase5_contract fixtures/phase5_contract
expect_status 2 "comparison failure" compare fixtures/does-not-exist fixtures/phase5_contract
expect_status 0 "affected report" affected HEAD fixtures/phase5_contract
  expect_status 0 "affected format text" affected HEAD --format text fixtures/phase5_contract
  expect_status 0 "affected format sarif" affected HEAD --format sarif fixtures/phase5_contract
  expect_status 64 "affected unknown format" affected HEAD --format xml fixtures/phase5_contract
expect_status 2 "affected index failure" affected HEAD fixtures/does-not-exist
expect_status 64 "affected missing root" affected HEAD
expect_status 64 "affected option-shaped ref" affected --strict fixtures/phase5_contract
expect_status 0 "graph dot" graph --format dot fixtures/phase5_contract
expect_status 0 "graph json" graph --format json fixtures/phase5_contract
expect_status 0 "graph mermaid" graph --format mermaid fixtures/phase5_contract
expect_status 0 "graph anon" graph --format anon fixtures/phase5_contract
expect_status 0 "graph html" graph --format html fixtures/phase5_contract
  expect_status 0 "graph level file" graph --format json --level file fixtures/phase5_contract
  expect_status 0 "graph level type" graph --format dot --level type fixtures/phase5_contract
  expect_status 0 "graph level html" graph --format html --level file fixtures/phase5_contract
  expect_status 0 "graph collapse" graph --format json --level file --collapse 1 fixtures/phase5_contract
  expect_status 64 "graph unknown level" graph --format json --level module fixtures/phase5_contract
  expect_status 64 "graph collapse without file level" graph --format json --collapse 1 fixtures/phase5_contract
  expect_status 64 "graph collapse below one" graph --format json --level file --collapse 0 fixtures/phase5_contract
  expect_status 64 "graph duplicate level" graph --format json --level file --level type fixtures/phase5_contract
expect_status 2 "graph failure" graph --format dot fixtures/does-not-exist
expect_status 0 "skill" skill
expect_status 0 "bridges" bridges --format json fixtures/phase5_contract
expect_status 2 "bridges failure" bridges --format json fixtures/does-not-exist
  expect_status 0 "bridges project override" bridges --format json --project fixtures fixtures/phase5_contract
  expect_status 64 "bridges project not containing root" bridges --format json --project fixtures/phase5_contract/lib fixtures/phase5_contract
  expect_status 64 "bridges duplicate project" bridges --format json --project fixtures --project fixtures fixtures/phase5_contract
  expect_status 64 "bridges project missing value" bridges --format json --project
expect_status 0 "routes client" routes --role client --format json fixtures/phase5_contract
  expect_status 0 "routes include tests" routes --role client --include-tests --service example fixtures/phase5_contract
  expect_status 64 "routes missing role" routes fixtures/phase5_contract
  expect_status 64 "routes server role" routes --role server fixtures/phase5_contract
  expect_status 64 "routes unknown format" routes --role client --format text fixtures/phase5_contract
  expect_status 64 "routes missing wrappers file" routes --role client --wrappers fixtures/does-not-exist.json fixtures/phase5_contract
  expect_status 2 "routes failure" routes --role client fixtures/does-not-exist
expect_status 0 "language traversal" impact --format language-traversal fixtures/phase5_contract project:lib/a.dart::a
  expect_status 0 "language traversal dependencies" impact --format language-traversal --direction dependencies --revision rev-1 fixtures/phase5_contract project:lib/a.dart::a
  expect_status 64 "language traversal root not found" impact --format language-traversal fixtures/phase5_contract project:lib/missing.dart::x
  expect_status 64 "language traversal no roots" impact --format language-traversal fixtures/phase5_contract
  expect_status 64 "language traversal impact-only option" impact --format language-traversal --since HEAD fixtures/phase5_contract project:lib/a.dart::a
  expect_status 0 "baseline write" baseline --write "$TEMPORARY_DIRECTORY/baseline.json" fixtures/phase5_contract
  expect_status 0 "dead with written baseline" dead --format json --baseline "$TEMPORARY_DIRECTORY/baseline.json" fixtures/phase5_contract
  expect_status 1 "dead test-only corpus has a dead declaration" dead --format json fixtures/test_only_corpus
  expect_status 0 "dead report-test-only is info" dead --report-test-only --format json fixtures/test_only_corpus
  expect_status 0 "dead report-test-only text" dead --report-test-only --format text fixtures/test_only_corpus
  expect_status 1 "dead markdown" dead --format markdown fixtures/phase5_contract
  expect_status 0 "dead test-only markdown" dead --report-test-only --format markdown fixtures/test_only_corpus
  CODEOWNERS_FILE="$TEMPORARY_DIRECTORY/CODEOWNERS"
  printf 'lib/ @lib-team\n' > "$CODEOWNERS_FILE"
  expect_status 1 "dead codeowners report" dead --format codeowners --codeowners "$CODEOWNERS_FILE" fixtures/test_only_corpus
  expect_status 64 "dead codeowners without file" dead --format codeowners fixtures/test_only_corpus
  expect_status 64 "codeowners option without codeowners format" dead --format json --codeowners "$CODEOWNERS_FILE" fixtures/test_only_corpus
  expect_status 2 "codeowners file missing" dead --format codeowners --codeowners "$TEMPORARY_DIRECTORY/absent" fixtures/test_only_corpus
  expect_status 0 "dead redundant-public is info" dead --report-redundant-public --format json fixtures/test_only_corpus
  expect_status 64 "dead redundant-public with test-only" dead --report-redundant-public --report-test-only --format json fixtures/test_only_corpus
  expect_status 64 "dead report-test-only with explain" dead --report-test-only --explain project:lib/prod.dart::onlyReachedByTest --format json fixtures/test_only_corpus
  expect_status 64 "dead report-test-only with baseline" dead --report-test-only --baseline "$TEMPORARY_DIRECTORY/baseline.json" --format json fixtures/test_only_corpus
  expect_status 0 "dead override-only corpus has no dead finding" dead --format json fixtures/override_only_corpus
  expect_status 0 "dead report-override-only is info" dead --report-override-only --format json fixtures/override_only_corpus
  expect_status 0 "dead report-override-only closed-app sarif" dead --report-override-only --closed-app --format sarif fixtures/override_only_corpus
  expect_status 64 "dead override-only with test-only" dead --report-override-only --report-test-only --format json fixtures/override_only_corpus
  expect_status 64 "dead override-only with baseline" dead --report-override-only --baseline "$TEMPORARY_DIRECTORY/baseline.json" --format json fixtures/override_only_corpus
  expect_status 1 "dead closed-app findings" dead --format json --closed-app fixtures/closed_app
  expect_status 0 "baseline write closed-app" baseline --write "$TEMPORARY_DIRECTORY/baseline-closed.json" --closed-app fixtures/closed_app
  expect_status 0 "dead closed-app with baseline" dead --format json --closed-app --baseline "$TEMPORARY_DIRECTORY/baseline-closed.json" fixtures/closed_app
  expect_status 64 "dead closed-app with redundant-public" dead --report-redundant-public --closed-app --format json fixtures/closed_app
  expect_status 1 "deps hygiene findings" deps --format json fixtures/dependency_audit
  expect_status 0 "deps clean manifest" deps fixtures/closed_app
  expect_status 64 "deps usage error" deps
  expect_status 64 "deps unknown format" deps --format xml fixtures/closed_app
  expect_status 1 "deps format github-actions findings" deps --format github-actions fixtures/dependency_audit
  expect_status 0 "deps format github-actions clean" deps --format github-actions fixtures/closed_app
  expect_status 1 "dup findings" dup --format json fixtures/duplication
  expect_status 1 "dup format github-actions findings" dup --format github-actions fixtures/duplication
  expect_status 0 "dup format github-actions clean" dup --format github-actions --min-tokens 200 fixtures/duplication
  expect_status 1 "dup kinds duplicate-block" dup --kinds duplicate-block --format json fixtures/duplication
  expect_status 64 "dup unknown kind" dup --kinds declaration fixtures/duplication
  expect_status 64 "dup usage error" dup --min-tokens
  expect_status 0 "dead kinds file" dead --format json --kinds file fixtures/test_only_corpus
  expect_status 64 "dead kinds with explain" dead --explain project:lib/prod.dart::onlyReachedByTest --kinds file --format json fixtures/test_only_corpus
  expect_status 64 "deps unknown kind" deps --kinds declaration fixtures/closed_app
  expect_status 1 "deps workspace audit" deps --workspace --format json fixtures/workspace_audit
  expect_status 2 "deps workspace without root" deps --workspace fixtures/closed_app
  expect_status 64 "deps duplicate workspace" deps --workspace --workspace fixtures/closed_app
  expect_status 0 "runtime workspace" runtime --workspace fixtures/workspace_audit
  expect_status 64 "runtime duplicate workspace" runtime --workspace --workspace fixtures/workspace_audit
  expect_status 0 "graph incremental user cache" graph --format json --incremental-user-cache fixtures/phase5_contract
  expect_status 0 "graph incremental user cache reuse" graph --format json --incremental-user-cache fixtures/phase5_contract
  expect_status 1 "dead incremental user cache findings" dead --format json --incremental-user-cache fixtures/test_only_corpus
  expect_status 64 "incremental user cache with incremental dir" graph --format json --incremental-user-cache --incremental "$TEMPORARY_DIRECTORY/facts" fixtures/phase5_contract
  expect_status 64 "duplicate incremental user cache" graph --format json --incremental-user-cache --incremental-user-cache fixtures/phase5_contract
  expect_status 64 "incremental user cache on runtime" runtime --incremental-user-cache fixtures/runtime_corpus
  expect_status 0 "setup prints" setup
  expect_status 64 "setup install missing directory" setup --install "$TEMPORARY_DIRECTORY/no-such-dir"
  mkdir -p "$TEMPORARY_DIRECTORY/setup-target"
  expect_status 0 "setup install" setup --install "$TEMPORARY_DIRECTORY/setup-target"
  expect_status 64 "setup install conflict without force" setup --install "$TEMPORARY_DIRECTORY/setup-target"
  expect_status 0 "setup install force" setup --install "$TEMPORARY_DIRECTORY/setup-target" --force
  expect_status 0 "setup uninstall" setup --uninstall "$TEMPORARY_DIRECTORY/setup-target"
  # 짝 없는 안내 블록 표지는 사람이 고친 흔적 — 덮어쓰지 않고 실패한다.
  mkdir -p "$TEMPORARY_DIRECTORY/setup-badguide"
  printf '<!-- dartograph:begin -->\n' > "$TEMPORARY_DIRECTORY/setup-badguide/CLAUDE.md"
  expect_status 2 "setup install malformed guide markers" setup --install "$TEMPORARY_DIRECTORY/setup-badguide"
  expect_status 0 "setup cursor print" setup --target cursor
  expect_status 0 "setup cursor install" setup --target cursor --install "$TEMPORARY_DIRECTORY/setup-target"
  expect_status 0 "setup cursor uninstall" setup --target cursor --uninstall "$TEMPORARY_DIRECTORY/setup-target"
  expect_status 64 "setup cursor install missing directory" setup --target cursor --install "$TEMPORARY_DIRECTORY/no-such-dir"
  expect_status 0 "setup opencode print" setup --target opencode
  expect_status 0 "setup opencode install" setup --target opencode --install "$TEMPORARY_DIRECTORY/setup-target"
  expect_status 0 "setup opencode uninstall" setup --target opencode --uninstall "$TEMPORARY_DIRECTORY/setup-target"
  expect_status 64 "setup unknown target" setup --target vscode
  expect_status 64 "setup duplicate target" setup --target cursor --target opencode
  export CODEX_HOME="$TEMPORARY_DIRECTORY/codex-home"
  expect_status 0 "setup codex print" setup --target codex
  expect_status 0 "setup codex install" setup --target codex --install
  expect_status 0 "setup codex install idempotent" setup --target codex --install
  expect_status 0 "setup codex install force" setup --target codex --install --force
  # codex는 전역 설정만 다룬다 — 루트 인자는 usage 오류다.
  expect_status 64 "setup codex install with root" setup --target codex --install "$TEMPORARY_DIRECTORY/setup-target"
  expect_status 0 "setup codex uninstall" setup --target codex --uninstall
  # 없는 항목의 해제는 성공으로 넘어간다(멱등).
  expect_status 0 "setup codex uninstall when absent" setup --target codex --uninstall
  CHANGES_FILE="$TEMPORARY_DIRECTORY/changes.json"
  printf '["lib/a.dart"]' > "$CHANGES_FILE"
  expect_status 0 "impact changed" impact --changed "$CHANGES_FILE" --format json fixtures/phase5_contract
  expect_status 0 "impact changed text" impact --changed "$CHANGES_FILE" fixtures/phase5_contract
  expect_status 0 "impact changed markdown" impact --changed "$CHANGES_FILE" --format markdown fixtures/phase5_contract
  expect_status 0 "impact changed sarif" impact --changed "$CHANGES_FILE" --format sarif fixtures/phase5_contract
  expect_status 0 "impact changed github-actions" impact --changed "$CHANGES_FILE" --format github-actions fixtures/phase5_contract
  expect_status 0 "impact changed test-list" impact --changed "$CHANGES_FILE" --format test-list fixtures/phase5_contract
  expect_status 0 "impact changed agent" impact --changed "$CHANGES_FILE" --format agent fixtures/phase5_contract
  # --limit은 impacted와 coverage 목록을 자르고 limitation을 더할 뿐 종료 코드를 바꾸지 않는다.
  expect_status 0 "impact changed limit" impact --changed "$CHANGES_FILE" --limit 1 --format json fixtures/phase5_contract
  expect_status 0 "impact symbol" impact --symbol project:lib/a.dart::a --format json fixtures/phase5_contract
  expect_status 0 "impact since" impact --since HEAD --format json fixtures/phase5_contract
  expect_status 64 "impact no seed" impact fixtures/phase5_contract
  expect_status 64 "impact two seeds" impact --since HEAD --symbol project:lib/a.dart::a fixtures/phase5_contract
  expect_status 64 "impact unknown format" impact --since HEAD --format xml fixtures/phase5_contract
  expect_status 64 "impact unknown fail-on" impact --since HEAD --fail-on sometimes fixtures/phase5_contract
  expect_status 64 "impact duplicate since" impact --since A --since B fixtures/phase5_contract
  expect_status 64 "impact missing symbol" impact --symbol project:lib/missing.dart fixtures/phase5_contract
  expect_status 64 "impact zero depth" impact --since HEAD --depth 0 fixtures/phase5_contract
  expect_status 64 "impact zero limit" impact --since HEAD --limit 0 fixtures/phase5_contract
  expect_status 2 "impact failure" impact --changed "$CHANGES_FILE" fixtures/does-not-exist
  expect_status 0 "runtime report" runtime fixtures/runtime_corpus
  expect_status 0 "runtime text" runtime --format text fixtures/runtime_corpus
  expect_status 0 "runtime json" runtime --format json --verify fixtures/runtime_corpus
  expect_status 0 "runtime markdown" runtime --format markdown fixtures/runtime_corpus
  expect_status 0 "runtime github-actions" runtime --format github-actions fixtures/runtime_corpus
  expect_status 0 "runtime sarif" runtime --format sarif fixtures/runtime_corpus
  expect_status 0 "runtime detect only" runtime --no-verify fixtures/runtime_corpus
  expect_status 0 "runtime limit" runtime --limit 1 --format json fixtures/runtime_corpus
  expect_status 0 "runtime env override" runtime --env RUNTIME_CORPUS_TOKEN=present fixtures/runtime_corpus
  expect_status 0 "runtime dart-define override" runtime --dart-define RUNTIME_CORPUS_BASE_URL=https://example.com fixtures/runtime_corpus
  expect_status 0 "runtime fail-on none" runtime --fail-on none fixtures/runtime_corpus
  expect_status 0 "runtime execute entrypoint" runtime --execute bin/corpus_worker.dart fixtures/runtime_corpus
  EXECUTION_DIR="$TEMPORARY_DIRECTORY/runtime-execution"
  mkdir -p "$EXECUTION_DIR/bin"
  cat >"$EXECUTION_DIR/pubspec.yaml" <<'YAML'
name: runtime_execution_probe
environment:
  sdk: '>=3.11.0 <4.0.0'
YAML
  cat >"$EXECUTION_DIR/bin/main.dart" <<'DART'
import 'dart:io';
void main() => File('executed.txt').writeAsStringSync('executed');
DART
  expect_status 0 "runtime execute succeeds through installed binary" runtime --execute bin/main.dart --fail-on low "$EXECUTION_DIR"
  if [[ ! -f "$EXECUTION_DIR/executed.txt" ]] || [[ "$(cat "$EXECUTION_DIR/executed.txt")" != "executed" ]]; then
    echo "  FAIL  runtime entrypoint did not produce its execution witness"
    FAILURES=$((FAILURES + 1))
  fi
  expect_status 1 "runtime fail-on medium findings" runtime --fail-on medium fixtures/runtime_corpus
  expect_status 1 "runtime fail-on high findings" runtime --fail-on high fixtures/runtime_corpus
  expect_status 64 "runtime missing root" runtime
  expect_status 64 "runtime unknown format" runtime --format xml fixtures/runtime_corpus
  expect_status 64 "runtime unknown fail-on" runtime --fail-on sometimes fixtures/runtime_corpus
  expect_status 64 "runtime duplicate format" runtime --format json --format text fixtures/runtime_corpus
  expect_status 64 "runtime duplicate verify" runtime --verify --no-verify fixtures/runtime_corpus
  expect_status 64 "runtime duplicate fail-on" runtime --fail-on none --fail-on high fixtures/runtime_corpus
  expect_status 64 "runtime env missing value" runtime --env
  expect_status 64 "runtime env without equals" runtime --env RUNTIME_CORPUS_TOKEN fixtures/runtime_corpus
  expect_status 64 "runtime dart-define missing value" runtime --dart-define
  expect_status 64 "runtime empty definition key" runtime --dart-define =value fixtures/runtime_corpus
  expect_status 64 "runtime zero limit" runtime --limit 0 fixtures/runtime_corpus
  expect_status 64 "runtime execute missing value" runtime --execute
  expect_status 64 "runtime execute unknown entrypoint" runtime --execute bin/nope.dart fixtures/runtime_corpus
  expect_status 0 "runtime kinds filter" runtime --kinds env --format json fixtures/runtime_corpus
  expect_status 0 "runtime statuses filter" runtime --statuses missing --format json fixtures/runtime_corpus
  expect_status 1 "runtime kinds keeps risk gate" runtime --kinds env --fail-on high fixtures/runtime_corpus
  expect_status 64 "runtime unknown kinds" runtime --kinds bogus fixtures/runtime_corpus
  expect_status 64 "runtime unknown statuses" runtime --statuses bogus fixtures/runtime_corpus
  expect_status 64 "runtime statuses without verify" runtime --no-verify --statuses missing fixtures/runtime_corpus
  expect_status 64 "runtime duplicate kinds" runtime --kinds env --kinds config fixtures/runtime_corpus
  expect_status 64 "runtime duplicate statuses" runtime --statuses missing --statuses present fixtures/runtime_corpus
  expect_status 64 "runtime empty kinds value" runtime --kinds "" fixtures/runtime_corpus
  expect_status 64 "runtime two roots" runtime fixtures/phase5_contract fixtures/runtime_corpus
  expect_status 2 "runtime failure" runtime --format json fixtures/does-not-exist
  LEDGER_DIR="$TEMPORARY_DIRECTORY/ledger"
  expect_status 0 "history missing ledger is empty" history --ledger "$LEDGER_DIR"
  expect_status 64 "history missing ledger option" history
  expect_status 64 "history unknown format" history --ledger "$LEDGER_DIR" --format sarif
  expect_status 1 "record a dead run" dead --format json --record "$LEDGER_DIR" fixtures/test_only_corpus
  expect_status 0 "record a graph run" graph --format json --record "$LEDGER_DIR" fixtures/phase5_contract
  expect_status 0 "history after record" history --ledger "$LEDGER_DIR"
  expect_status 0 "history commit filter" history --ledger "$LEDGER_DIR" --commit deadbeef
  expect_status 0 "history json" history --ledger "$LEDGER_DIR" --format json
  expect_status 64 "record missing option value" graph --format json --record --level file fixtures/phase5_contract
  expect_status 64 "record duplicate" dead --format json --record "$LEDGER_DIR" --record "$LEDGER_DIR" fixtures/phase5_contract
  expect_status 64 "record on non-recordable command" init --record "$LEDGER_DIR" "$TEMPORARY_DIRECTORY/init-record"
  expect_status 64 "mcp with arguments" mcp --help
  INIT_DIR="$TEMPORARY_DIRECTORY/init-test"
  mkdir -p "$INIT_DIR"
  expect_status 0 "init" init "$INIT_DIR"
  expect_status 64 "init conflict without force" init "$INIT_DIR"
  expect_status 0 "init force overwrite" init --force "$INIT_DIR"
  expect_status 2 "init failure on non-existent directory" init "$TEMPORARY_DIRECTORY/does-not-exist"
  expect_status 2 "init failure on file target" init "$INIT_DIR/dartograph.yaml"
  expect_status 64 "init duplicate force" init --force --force "$INIT_DIR"
  expect_status 64 "init multiple positional arguments" init "$INIT_DIR" "$INIT_DIR"
  INIT_DEFAULT_DIR="$TEMPORARY_DIRECTORY/init-default"
  mkdir -p "$INIT_DEFAULT_DIR"
  pushd "$INIT_DEFAULT_DIR" >/dev/null
  expect_status 0 "init default directory" init
  popd >/dev/null
  # 분석 SDK가 environment.sdk 하한보다 낮으면 sdk-below-minimum 한계만 더한다.
  # 발견이 없으면 dead는 여전히 0이다(한계는 실패도 발견도 아니다).
  SDK_FLOOR_DIR="$TEMPORARY_DIRECTORY/sdk-floor"
  mkdir -p "$SDK_FLOOR_DIR/lib"
  printf 'name: sdk_floor\nenvironment:\n  sdk: ^99.0.0\n' >"$SDK_FLOOR_DIR/pubspec.yaml"
  printf 'class Floor {}\n' >"$SDK_FLOOR_DIR/lib/sdk_floor.dart"
  expect_status 0 "dead with an SDK below environment.sdk" dead --format json "$SDK_FLOOR_DIR"

# SDK 탐색(#160): 컴파일된 바이너리는 자기 자신이 dart VM이 아니므로 SDK를 PATH·
# DART_SDK·FLUTTER_ROOT에서 찾는다. 찾지 못하면 analyzer 기본값으로 추측하지 않고
# 실패(2)다. 이 스크립트가 직접 컴파일한 바이너리에만 적용한다 — 인자로 받은 설치본은
# `dart pub global`의 셸 래퍼일 수 있어 PATH에 dart가 없으면 실행 자체가 안 된다.
# 사용자 캐시는 [home]으로 고정한다. 데워진 캐시가 SDK 부재를 가리지 않는지도 계약이다.
expect_status_in_environment() {
  local expected="$1"
  local description="$2"
  local home="$3"
  shift 3
  local -a variables=()
  while [[ "$1" != "--" ]]; do
    variables+=("$1")
    shift
  done
  shift
  env -i HOME="$home" XDG_CACHE_HOME="$home/cache" "${variables[@]}" \
    "$BINARY" "$@" >/dev/null 2>&1
  local actual=$?
  if [[ "$actual" -eq "$expected" ]]; then
    printf '  ok    %-3s %s\n' "$actual" "$description"
  else
    printf '  FAIL  %-3s %s (expected %s)\n' "$actual" "$description" "$expected"
    FAILURES=$((FAILURES + 1))
  fi
}

if [[ $# -eq 0 ]]; then
  EMPTY_PATH_DIR="$TEMPORARY_DIRECTORY/empty-path"
  COLD_HOME="$TEMPORARY_DIRECTORY/sdk-cold-home"
  WARM_HOME="$TEMPORARY_DIRECTORY/sdk-warm-home"
  FLUTTER_HOME="$TEMPORARY_DIRECTORY/sdk-flutter-home"
  mkdir -p "$EMPTY_PATH_DIR" "$COLD_HOME" "$WARM_HOME" "$FLUTTER_HOME"
  SDK_FIXTURE="$PWD/fixtures/phase5_contract"
  expect_status_in_environment 2 "no Dart SDK located" "$COLD_HOME" \
    PATH="$EMPTY_PATH_DIR" -- cycles "$SDK_FIXTURE"
  DART_ON_PATH="$(command -v dart || true)"
  DART_SDK_DIR=""
  if [[ -n "$DART_ON_PATH" ]]; then
    DART_SDK_DIR="$(cd "$(dirname "$(readlink -f "$DART_ON_PATH")")/.." && pwd)"
  fi
  if [[ -f "$DART_SDK_DIR/lib/_internal/sdk_library_metadata/lib/libraries.dart" ]]; then
    expect_status_in_environment 0 "Dart SDK from DART_SDK only" "$WARM_HOME" \
      PATH="$EMPTY_PATH_DIR" DART_SDK="$DART_SDK_DIR" -- cycles "$SDK_FIXTURE"
    expect_status_in_environment 2 "no Dart SDK after a warm cache" "$WARM_HOME" \
      PATH="$EMPTY_PATH_DIR" -- cycles "$SDK_FIXTURE"
    FLUTTER_LAYOUT="$TEMPORARY_DIRECTORY/flutter"
    mkdir -p "$FLUTTER_LAYOUT/bin/cache"
    ln -s "$DART_SDK_DIR" "$FLUTTER_LAYOUT/bin/cache/dart-sdk"
    printf '#!/bin/sh\nexec "$(dirname "$0")/cache/dart-sdk/bin/dart" "$@"\n' \
      >"$FLUTTER_LAYOUT/bin/dart"
    chmod +x "$FLUTTER_LAYOUT/bin/dart"
    expect_status_in_environment 0 "Dart SDK behind a Flutter bin/dart wrapper" \
      "$FLUTTER_HOME" PATH="$FLUTTER_LAYOUT/bin" -- cycles "$SDK_FIXTURE"
  else
    echo "  skip      Dart SDK cases: the dart on PATH is not inside a Dart SDK"
  fi
fi

if [[ "$FAILURES" -ne 0 ]]; then
  echo "CLI contract failed: $FAILURES case(s)" >&2
  exit 1
fi

echo "CLI contract passed"
