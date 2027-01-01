# dartograph

<img src="editors/vscode/icon.png" alt="dartograph의 새 마스코트 Scout" width="112" height="112" align="right">

Dart/Flutter 코드베이스를 위한 질의 가능한 의존성 그래프. [cartograph](https://github.com/ictechgy/cartograph)(Swift)의 자매 프로젝트다.

[English README](README.md)

**MIT 라이선스이며 상업적 사용을 포함해 영구 무료다.** 유료 티어, 라이선스 키, 좌석 수·LoC 제한, 텔레메트리, 계정 로그인은 영원히 없다.

## 30초 데모

실제 patch는 `dartograph impact --before <준비된-base-checkout> --format json <현재-checkout>`으로 분석한다.
두 checkout의 의존성과 생성 소스를 먼저 준비한다. 현재 checkout에는 작업 트리 편집이 있어도 된다.
삭제·이름 변경의 과거 경로와 현재 경로를 섞지 않고, 내용 지문·깊이/출력 제한·미해결 경로와
실제로 연결된 정적 테스트 후보를 함께 확인한다. [캡처 절차와 호환 안내](doc/USAGE.md#실제-변경의-이전현재-영향)를 따른다.
기존 `--since`·`--changed`·`--symbol`은 현재 그래프 질의이며 빈 결과는 안전 증명이 아니다.

저장소에 포함된 데모는 소스 체크아웃에서 `fixtures/closed_app` fixture를
실행한다. 실제 `dead`·`impact`·`query` 명령으로 도달 불가 선언, 변경 영향,
보존 루트의 근거를 확인할 수 있다. 미리보기는 실제 CLI 출력의 요약이고,
[asciinema v2 cast](doc/assets/demo/dartograph-demo.cast)는 전체 명령 출력과
스크립트가 덧붙인 종료 코드·질의 요약을 담는다. 재생 간격은 읽기 편하게
조정했다. [기록 스크립트](https://github.com/ictechgy/dartograph/blob/main/tool/record_demo.py)로
재현할 수 있다.

[![dartograph dead·impact·근거 질의 데모](doc/assets/demo/preview.svg)](doc/assets/demo/dartograph-demo.cast)

이름은 **Dart**와 cartograph를 섞었다.

## 왜 필요한가

DCM(구 dart_code_metrics)은 Flutter 프로젝트의 미사용 코드·파일을 검사하던 도구였으나 2023년 유료로 전환했다. 무료 티어는 **1인·50k LoC 이하**이고, 이 도구와 가장 겹치는 선언 단위 미사용 코드·의존성 검사는 유료 플랜에 묶여 있어 팀 단위로 쓰거나 프로젝트 규모가 크면 비용을 내야 한다.

dartograph는 그 공백을 메운다: **상업적 사용을 포함해 영구 무료(MIT)** — Periphery가 상업화된 뒤 cartograph가 Swift에서 그랬던 것과 같다. 무료 대안들도 개별 조각(참조 검색·린트·파일 단위 그래프)은 커버하지만, 심볼 단위 도달성과 그 근거·변경 전 영향 분석·런타임 입력 검증·에이전트 질의 MCP를 한 도구로 묶은 사례는 없다.

- 진실의 원천은 텍스트 검색이 아니라 `package:analyzer`, 즉 Dart 팀의 공식 분석기 패키지다.
- 미사용 코드·미사용 파일·순환 의존·레이어 규칙·아키텍처 지표를 한 그래프에서 산출한다.
- 모든 답은 근거를 함께 싣는다. dartograph는 삭제 판정을 내리지 않는다.
- `query`와 `skill`은 처음부터 내장돼 코딩 에이전트가 활용하도록 설계됐다.

## 설치

이 checkout의 대상은 **0.19.0**이다. 같은 버전의 패키지는 [pub.dev](https://pub.dev/packages/dartograph)에서 확인한다. 리다이렉트 factory의 순환 결과 변화와 라이브러리 순환 게이트 `cycles --strict --level file`은 [변경 이력](CHANGELOG.ko.md)을 참고한다.

dartograph는 순수 Dart CLI라 Flutter SDK를 필요로 하지 않는다. Dart SDK 3.11 이상에서 동작한다.

```bash
dart pub global activate dartograph 0.19.0
# 또는 Dart 3.11+에서는 AOT 컴파일 설치:
dart install dartograph
dartograph --version
```

AOT 설치본(`dart install`, `dart compile exe`로 만든 바이너리)은 그 자체가 Dart VM이 아니다. 그래서 분석에 쓸 Dart SDK를 실행 파일 두 단계 위(Dart VM에서 실행할 때의 VM SDK), `DART_SDK` 환경변수, `$FLUTTER_ROOT/bin/cache/dart-sdk`, `PATH`의 `dart`, 실행 파일 옆 `dart-sdk`, 실행 파일 디렉터리 자체 순서로 찾는다. `DART_SDK`·`FLUTTER_ROOT`가 이제 `PATH`의 `dart`보다 우선한다(0.17.0은 `PATH`만 봤다). Flutter의 `bin/dart`는 래퍼 스크립트라 그 아래 `bin/cache/dart-sdk`를 쓴다. SDK를 찾지 못하면 분석 명령이 `Analysis failed: the Dart SDK could not be located.`와 함께 종료 코드 2로 끝난다. SDK의 `bin` 디렉터리를 `PATH`에 두거나 `DART_SDK`를 지정한다. `dart pub global activate` 설치본은 Dart VM 위에서 돌며 그 SDK를 쓴다. 분석한 패키지의 `environment.sdk` 하한보다 오래된 SDK도 그대로 쓰고, 분석 명령이 그 사실을 `sdk-below-minimum:` 한계로 알린다([분석 한계와 보장](#분석-한계와-보장) 참고).

릴리스는 [pub.dev](https://pub.dev/packages/dartograph)와 [GitHub Releases](https://github.com/ictechgy/dartograph/releases)에 공개한다. 릴리스 검증에는 전체 테스트 스위트·라인 커버리지 게이트·패키지 dry-run이 포함된다. 이전 실제 프로젝트 dogfooding과 SDK·버전별 한계는 [analyzer 검증 기록](doc/DECISION-analyzer.md)에 보존하며, 모든 패치 릴리스에서 그 측정을 다시 수행한다는 뜻은 아니다.

## 사용

대부분의 명령은 분석할 Dart 패키지의 루트를 마지막 인자로 받는다. 아래 예시는 전역 설치를 가정한다. 소스 체크아웃에서는 각 명령 앞에 `dart run`을 붙인다(예: `dart run dartograph graph --format dot .`).

```bash
# 설정 템플릿 초기화
dartograph init .

# 그래프 & 죽은 코드
dartograph graph --format dot .
dartograph graph --format html .
dartograph dead --format text .

# baseline & 좁혀진 CI 보고
dartograph baseline --write .dartograph-baseline.json .
dartograph dead --format github-actions \
  --baseline .dartograph-baseline.json --since origin/main .

# 독립 앱: 공개 API 보존 해제 · pubspec 위생 감사
dartograph dead --closed-app --format text .
dartograph deps .

# 심볼 질의
dartograph query ApiClient --baseline .dartograph-baseline.json .
dartograph query --batch requests.json .

# 변경 영향
dartograph compare ../before-checkout ../after-checkout
dartograph affected origin/main .

# 변경 영향 사전 점검 & 런타임 의존성
printf '["lib/api.dart"]\n' > changes.json
dartograph impact --changed changes.json .
dartograph runtime .

# 중복 코드, 순환, 레이어 규칙, 지표
dartograph dup .
dartograph cycles --strict .
dartograph rules --config layers.yaml --strict .
dartograph metrics .

# Flutter 브리지 사실, 에이전트 스킬·설정, MCP 서버
dartograph bridges --format json .
dartograph bridges --messages --format json .
dartograph bridges --events --format json .
dartograph schema --format json .
dartograph routes --role client --wrappers http-wrappers.json .
dartograph impact --format language-traversal --roots-from dart.http.json .
dartograph skill
dartograph setup --install .
dartograph mcp
```

전체 인자·출력 형식·종료 코드·CI 예시는 [`doc/USAGE.md`](doc/USAGE.md)에 있다.

- `--since`는 전체 프로젝트 그래프를 먼저 만든 뒤 보고 위치를 변경 지점으로 좁힌다. 기준 ref 이후 커밋, staged·unstaged 변경, untracked 파일을 모두 다루므로 CI에서는 전체 Git 이력이 필요하다. 출력 형식은 `text`, `json`, `github-actions`, `sarif`다.
- `--baseline <file>`은 `baseline --write`로 기록한 finding을 정확히 억제해, 알려진 죽은 코드가 CI를 실패시키지 않고 새 finding만 드러나게 한다.
- `query`는 한 심볼에 관한 질문에 답한다 — 양방향 이웃, 멤버, 보존 경로, baseline 상태, 한계 — 전체 그래프를 덤프하는 대신 cartograph와 같은 필드 이름을 쓴다.
- `affected <git-ref>`는 어떤 라이브러리가 Git 리비전 이후 변경됐는지, 어떤 라이브러리가 그것들에 전이적으로 의존하는지를 보고하며, 각 의존자는 변경 라이브러리까지의 최단 의존 경로를 근거로 싣는다.
- `compare <before> <after>`는 같은 패키지의 두 체크아웃을 비교해 추가·제거된 정점·간선·보존 루트와 새로 도달 불가능해지거나 도달 가능해진 것을 산출한다(새로 도달 불가능해진 선언은 before-path·제거된 간선·제거된 루트를 근거로 싣는다). `--since`와 달리 보고 위치를 필터링하는 게 아니라 두 그래프 전체를 비교한다.
- `bridges`는 Flutter `MethodChannel` 생성과 `invokeMethod`·`invokeListMethod`·`invokeMapMethod` 사실을 [`GRAPH-EXCHANGE`](https://github.com/ictechgy/isthmus/blob/main/docs/GRAPH-EXCHANGE.md) v1 형식으로 출력한다 — [isthmus](https://github.com/ictechgy/isthmus)가 플랫폼 경계에 걸쳐 조인하는 브리지 사실 형식이며, cartograph도 같은 형식을 생산한다. 각 사실은 MethodChannel provenance, 어휘 범위, UTF-8 위치, UTC 밀리초 시각을 싣는다. 동적 채널 이름은 사실로 남고, 미귀속 호출·잘못된 형태의 호출·부분 파싱·EventChannel·BasicMessageChannel은 기본 명령에서 사실로 읽히지 않고 한계로 집계된다.
- `schema`는 persistence `relation-use` 사실(bridge-facts v1, `target: "persistence"`)을 내서 isthmus가 Dart 코드와 [schemagraph](https://github.com/ictechgy/schemagraph)가 내보낸 SQL 카탈로그를 조인하게 한다: sqflite의 SQL·테이블·컬럼 인자, sqlite3·postgres의 SQL 인자, drift `Table` 클래스·custom 쿼리·`.drift` 파일, floor `@Entity`·`@DatabaseView`·`@Query`, 대문자 SQL 문자열 리터럴. 수신자 타입은 해석하지 않으므로 `query` 같은 흔한 메서드 이름은 해당 패키지를 import한 파일에서만 센다. 비리터럴 SQL은 동적 사실로 남고, Isar·Hive 같은 비관계 저장소와 지원 밖 SQL 패키지는 사실이 아니라 한계로 보고된다. SQL 판독기는 kartograph·cartograph 추출기의 포트라 모든 생산자가 같은 SQL을 같게 읽는다.
- `routes --role client`는 package:http·dio·retrofit.dart·chopper 호출과 isthmus `http-wrappers` v1 파일로 선언한 래퍼 호출을 isthmus http `route-call` 사실(bridge-facts v1, `target: "http"`, `roles: ["client"]`)로 낸다. base URL 결합은 각 라이브러리 소스를 따른다: dio는 문자열 연결, retrofit.dart는 `@RestApi` base를 dio base에 해석한 뒤 dio처럼 경로를 붙이고, chopper는 코드 생성 시 합친 뒤 클라이언트 base와 슬래시 결합한다. `symbol.usr`는 감싸는 선언의 dartograph ID로 `impact`와 같은 id 공간이다. 증명하지 못한 경로·동사·신원은 동적 사실이나 한계로 남는다. 템플릿은 실제 라이브러리가 로컬 모의 서버에 보낸 요청과 일치하고 isthmus 공유 적합성 벡터를 101/101 통과한다(`schema`가 실행하는 `sql-relations` 14건을 더하면 115/115) — [HTTP 경계](doc/HTTP-ROUTES.md).
- `impact --format language-traversal`은 isthmus `trace`용 `language-traversal` v1 문서를 낸다: 여러 root(예: `--roots-from`으로 모든 `route-call` usr)를 한 번에 순회해 각 선언에 닿는 모든 root, 최단 경로 목격, root별 하한 근거 등급(`direct`, 재정의 디스패치를 거치면 `candidate`)을 싣는다. `unresolvedCalls`는 싣지 않는다. 모르는 root는 `root-not-found`로 남기고 64로 끝난다.
- `bridges --messages`와 `bridges --events`는 BasicMessageChannel의 `send` 호출과 EventChannel의 `receiveBroadcastStream` 호출을 위한 개발 소스 전용 opt-in producer다. `transport: "basic-message-channel"`/`"event-channel"`의 bridge-facts v2를 내며, 채널 생성만 send로 바꾸거나 MethodChannel 메서드를 지어내지 않는다. 동적 이름은 원래 소스 표현식을 유지한다. `channelPrefix`는 AST가 문자열 interpolation의 decoded 비어 있지 않은 선행 literal을 증명할 때만 내며, 완전한 runtime 주소나 instance identity의 증명이 아닌 후보 prefix다. `--messages`와 `--events`는 함께 쓸 수 없다.
- `impact`는 편집이 반영되기 전에 어떤 선언·테스트가 영향을 받는지 보고한다 — `--changed <file>`/`--symbol <id>`/`--since <ref>`로 시드를 주고 의존 경로를 근거로 싣는다. `runtime`은 실행 시점에만 드러나는 입력(환경변수·dart-define 읽기, 동적 로드, 설정 경로, 에셋, 외부 URL)을 찾아 현재 환경에 대해 판정하며, `--execute`는 진입점을 실행해 종료 코드와 stderr를 실행 증거로 남긴다.
- `--incremental <dir>`은 캐시된 분석 사실을 재사용해 CI 수준의 재실행 속도를 내고(`--incremental-user-cache`는 그 사실을 프로젝트 밖 사용자 캐시에 둔다 — 신뢰하지 않는 저장소에는 이쪽을 쓴다), `--workspace`는 pub workspace 집계를 옵트인한다(루트 pubspec의 `workspace:` 멤버를 함께 분석하고 `deps`는 패키지별 pubspec으로 감사한다. 멤버 자신의 `workspace:`가 선언한 중첩 멤버는 집계하지 않고 `workspace-members-not-indexed:`로 이름을 대거나 센다). `--record <dir>`/`history`는 실행 입력·버전·결과를 append-only 원장에 남긴다.
- 재사용 합성 액션([`action.yml`](action.yml))이 GitHub Actions용 CLI 래퍼다 — 게시 릴리스 또는 체크아웃한 소스 경로를 설치해 패키지를 분석하고 리포트 파일 하나를 쓴다(아래 예). [`.github/workflows/impact-precheck.yml`](.github/workflows/impact-precheck.yml)은 액션 대신 CLI를 직접 실행하는 더 큰 예시로, PR 댓글·SARIF 업로드·기본 브랜치 push의 `--fail-on high` 게이트를 담는다. 액션과 CLI 릴리스를 함께 고정한다. (릴리스 태그의) 커밋 SHA는 액션 자체를, `version`은 액션이 설치할 dartograph 릴리스를 고정한다. `version`이 비면 실행할 때마다 pub.dev의 최신 릴리스를 설치하고 notice를 남긴다.
  ```yaml
  - uses: ictechgy/dartograph@<commit-sha> # v0.19.0
    with:
      version: 0.19.0
      command: dead
      args: --format sarif
      output-file: dead.sarif
  ```
- `skill`은 바로 붙여넣을 수 있는 스킬을 출력하거나 `--install <dir>`로 디렉터리에 설치한다 — 코딩 에이전트가 근거 기반 답을 위해 dartograph를 어떻게 다루는지 가르치는 스킬이다.
- `setup`은 `claude`(기본)·`cursor`·`codex`·`opencode`용 에이전트 MCP 연동을 출력하거나 `--install [<root>]`로 설치한다(`--target <agent>`). Claude는 Dart 편집 뒤 영향 사전 점검을 돌리는 PostToolUse 훅(MCP 호출 불필요)과 그래프 질문을 dartograph 명령으로 안내하는 관리 `CLAUDE.md`/`AGENTS.md` 블록도 함께 쓴다. 기존 설정은 덮어쓰지 않고 병합하며, `--uninstall`은 dartograph 항목만 되돌린다.
- `dup`은 중복 코드 블록을 토큰 구조 기준 검토 후보로 보고하고, `dead`/`deps`/`dup`은 `--kinds <csv>`로 보고할 finding 종류를 좁힌다. `metrics`는 함수 수준 순환 복잡도와 핫스폿 순위도 산출한다.
- `cycles`, `rules`, `metrics`는 기본적으로 보고만 하고, `--strict`일 때 finding이 종료 코드 1이 된다. `cycles --level file`은 라이브러리 사이의 순환만 보고하고 한 파일 안의 재귀는 뺀다(기본 `symbol` 해상도는 보고한다). 지표는 라이브러리별 Ca, Ce, 불안정도, 추상도, 주계열(main sequence) 거리다 — 각 항목은 보고된 허용 오차 기준 영역(`main-sequence`·`zone-of-pain`·`zone-of-uselessness`, 결합이 전혀 없으면 `isolated`)도 함께 싣는다.
- `init`은 프로젝트 루트에 주석 달린 `dartograph.yaml` 설정 파일 템플릿을 생성한다(기존 설정이 있으면 `--force`로 덮어쓴다).
- `deps`는 pubspec 위생을 감사한다 — 선언됐는데 어느 소스도 import하지 않는 의존성, `lib/`에서 쓰이거나 한 번도 import되지 않는 dev 의존성, 선언 없이 참조되는 `package:` import. `executables`·`build.yaml` 빌더·`analysis_options` include/plugin, pubspec에 Flutter `fonts`·`assets`를 담은 패키지(`cupertino_icons` 등) 같은 도구 계약 의존은 사용으로 치고, 런타임 로딩·생성 코드·에셋 참조는 명시적 한계로 남긴다. finding은 삭제 지시가 아니라 검토 목록이다.
- `dead --closed-app`은 독립 실행 앱(Flutter 앱·CLI 실행 파일)에서 공개 API 보존을 끈다 — `lib/<package>.dart`가 export해도 `main`에서 도달하지 못하는 선언은 보고된다. `baseline --write --closed-app`과 짝을 이루며, 게시 라이브러리에는 쓰지 않는다.
- `dartograph mcp`는 세 개의 질의·검증 도구 외에 MCP 리소스(`dartograph://usage`·`skill`·`config`)와 프롬프트(`impact-precheck`·`dead-code-review`·`dependency-audit`·`duplication-review`)도 노출한다.
- 빌드 없는 VS Code 확장이 [마켓플레이스](https://marketplace.visualstudio.com/items?itemName=ictechgy.dartograph)에 게시됐다(소스: `editors/vscode/`) — CLI를 실행해 `dead`/`deps`/`dup`/`impact` JSON 발견을 Problems 진단으로 표시한다. 근거·한계를 유지하고 삭제 판정은 내리지 않는다. pub.dev의 [`dartograph_analysis_plugin`](https://pub.dev/packages/dartograph_analysis_plugin)은 `dead`/`dup` 발견을 `dart analyze`와 IDE 분석 서버의 `dartograph_dead_code`/`dartograph_duplicate_block` 진단으로 표시하고 `dartograph:ignore` quick fix를 제공한다.

`// dartograph:ignore` 줄 주석은 바로 다음에 오는 선언의 dead 보고를 억제한다(`retentionReason: inlineIgnore`로 보존) — 저장소 작성자의 결정이며 그래프 자체에 기록된다.

dartograph는 무엇을 삭제해도 안전한지 판정하지 않고 코드를 삭제하지도 않는다. 모든 finding에 붙은 근거와 한계는 사람의 검토가 필요하다. 프로젝트 전역 도달성 도구이며 `dart analyze`의 라이브러리 내부 `unused_element`를 재구현한 것이 아니다.

## 분석 한계와 보장

한계:

- 조건부 import/export: analyzer는 한 구성만 해석한다. 다른 구성의 라이브러리와 그것이 import하는 모든 라이브러리는 `conditionalConfiguration` 루트로 보존되므로, 선택되지 않은 분기에서만 닿는 코드는 보고되지 않는다. 그런 분기가 import하는 라이브러리의 무관한 선언도 함께 보존된다.
- 문서 주석의 식별자(`/// Replaces [LegacyParser].`)는 참조로 센다. 문서 주석에서만 언급되는 선언은 보고되지 않으며, 그 언급은 `impact`·`query`·`cycles`에도 나타난다.
- route table과 연결되지 않은 문자열 route는 한계로 보고되며 삭제 근거로 쓰이지 않는다.
- 소스보다 오래된 생성 코드는 한계로 보고된다; 생성 선언 자체는 보수적으로 보존된다. 생성 선언이 루트이므로 그것이 쓰는 손으로 쓴 선언도 보존된다. 예를 들어 생성된 `_$UserFromJson`이 만드는 모델 클래스는 다른 곳에서 쓰이지 않아도 보존된다. 생성 파일은 접미사로 인식한다: `.g.dart`·`.freezed.dart`·`.chopper.dart`·`.gr.dart`·`.mocks.dart`·`.mapper.dart`·`.gen.dart`와 protobuf `.pb*.dart`. injectable의 `.config.dart`처럼 사람이 쓴 파일도 쓰는 접미사는 추측하지 않으므로 그런 출력은 `retained_files`로 보존한다.
- 한 패키지에는 `main` 함수가 여러 개일 수 있다. 기본적으로 `lib/`, `bin/`, `example/` 아래의 모든 `main`이 보존된다. 실제 빌드 대상을 `dartograph.yaml`의 `entry_points`로 선언하면 그 파일들의 `main` 함수로 보존을 좁힌다(템플릿은 `dartograph init`으로 생성할 수 있다). `dartograph.yaml`이 잘못되면 분석 명령이 종료 코드 2와 함께 `Analysis failed: invalid dartograph.yaml: entry_points file does not exist: bin/cli.dart`처럼 무엇이 잘못됐는지 짚는 진단으로 끝난다.
- 분석 대상은 `lib/`, `bin/`, `example/`, `integration_test/`, `test/`뿐이다. `web/`, `tool/`, `hook/`, `benchmark/`, `test_driver/`에서만 쓰는 코드는 미도달로 보고되며, 이 디렉터리에 패키지(또는 `--workspace` 멤버)의 Dart 파일이 있으면 `unanalyzed-directories:` 한계가 그 수를 알린다. 그런 코드는 `retained_names`나 `retained_files`로 보존한다.
- `analysis_options.yaml`(또는 그것이 include한 파일)의 `analyzer: exclude:`가 제외한 파일은 분석하지 않는다. 다만 생성 파일(접미사로 인식)은 제외돼도 분석·보존한다. 제외된 파일에서만 쓰는 선언은 미도달로 보고되므로, 분석 명령이 분석 대상 소스 디렉터리에서 제외된 비생성 Dart 파일 수를 `options-excluded-files:` 한계로 알리고 앞의 세 경로를 적는다. include한 파일의 패턴 중 무엇이 적용되는지는 analyzer 버전에 따라 다르다. analyzer 14.6 이상(Dart 3.13 이상)은 모든 패턴을 그것을 include한 `analysis_options.yaml` 기준으로 적용한다. analyzer 14.3–14.5는 include한 파일 기준으로 해석해, 같은 디렉터리에서 include한 파일은 모든 패턴, 조상 디렉터리에서 include한 파일은 `**/` 패턴만 적용했고, 형제·하위 디렉터리나 `package:`로 include한 파일은 하나도 적용하지 않았다. 자기 `analysis_options.yaml`이 없는 패키지는 상위 디렉터리에서 가장 가까운 것을 쓰고, 그 패턴은 모든 analyzer 버전에서 그 파일의 디렉터리 기준이다.
- 패키지 `lib/` 아래에서 `lib/src/a%20b.dart`처럼 경로에 유효한 퍼센트 이스케이프나 `#`·`?`·`\`가 든 파일은 analyzer가 해석하지 않는다. 경로를 이스케이프하지 않고 `package:` URI를 만들어 그 URI가 다시 그 파일로 돌아오지 않기 때문이다. 그런 파일은 그래프에 없어 그 파일에서만 쓰는 선언이 미도달로 보고되므로, 분석 명령이 그 파일 수를 `unresolved-files:` 한계로 알리고 앞의 세 경로를 적는다.
- `dart:` 라이브러리는 dartograph가 찾은 Dart SDK(설치 참고)에서 해석한다. 그 SDK가 분석한 패키지(또는 `--workspace` 멤버)의 `environment.sdk` 하한보다 오래되면 그 SDK보다 새로운 SDK 라이브러리와 언어 기능이 해석되지 않을 수 있어 도달성이 불완전할 수 있다. 그러면 분석 명령이 해당 패키지 수를 세고 각 pubspec을 하한과 함께 적은 `sdk-below-minimum:` 한계를 더한다. finding과 종료 코드는 바뀌지 않는다. `environment.sdk`가 없거나 하한이 없는 제약을 쓴 패키지는 비교하지 않는다.
- 로컬 path dependency는 `dartograph.yaml`의 `source_packages`에 package root를 명시해야 그래프에 포함되는 opt-in 입력이다. 각 root는 프로젝트 안에 있고 `pubspec.yaml`과 `lib/`를 가져야 한다. 전체 pub cache를 순회하지 않고도 프로젝트에 vendor된 생성 Pigeon/Dart 소스를 포함시키는 데 유용하다.
- 생성자(기본·named·factory)는 별도 정점이 아니라 소속 클래스로 모델링된다. `Parser.fromJson(...)` 호출은 `Parser`로 가는 `call` 간선이고, 생성자 본문 안의 사용도 클래스에 귀속된다. 생성자 ID로 질의하면 `notFound`이고, 쓰이지 않는 생성자는 `dead`가 보고하지 않으며, 생성자 변경의 `impact`는 클래스 단위로 계산된다. 같은 이유로 리다이렉트 factory(`factory S() = C;`)는 factory 본문의 `C()`처럼 `S`에서 `C`로 가는 `call` 간선이다. 그래서 `S`가 타입으로만 쓰이고 그 factory를 아무도 부르지 않아도 `S`에 닿기만 하면 `C`도 도달한 것으로 본다.
- `lib/<package-name>.dart`가 export하는 공개 선언·공개 멤버는 외부 소비자 API로 보존된다. 공개 이름을 하나라도 export하는 대표 라이브러리 자체도 보존된다. `src/` 파일을 다시 export하기만 하는 대표 라이브러리는 파일 finding이 아니고, 그 라이브러리가 import·export하는 라이브러리도 도달한 것으로 센다(`dead --explain`이 대표 라이브러리에서 시작하는 경로를 보여 준다). `--closed-app`은 export한 선언과 함께 이 보존도 뺀다. 게시할 수 있는 패키지(`publish_to: none`이 아님)의 다른 최상위 `lib/*.dart` 라이브러리(예: `lib/testing.dart`)에 보존 루트가 아니어서 보고될 수 있는 공개 선언이나 공개 멤버가 있으면 `public-libraries:` 한계가 그 파일을 센다. `--workspace`에서는 멤버마다 그 멤버의 pubspec과 대표 라이브러리로 따로 세어 패키지당 한 줄을 싣고, `dead` finding에는 전처럼 루트 패키지의 줄과, 선언한 의존이나 `lib/`의 `package:` import로 그 finding의 패키지에 닿는 멤버의 줄이 붙는다(`dev_dependencies`와 테스트 import는 따르지 않는다). 대표 라이브러리의 export와 `retained_files`는 멤버까지 보존하지만, annotation·`// dartograph:ignore`·`retained_names`는 그 선언만 보존하므로 공개 멤버가 있는 그런 클래스는 계속 센다. 라이브러리의 part 파일에 있는 선언은 그 라이브러리의 것으로 센다.
- typedef는 그래프 정점이 아니다. typedef를 쓰는 곳은 별칭이 가리키는 타입의 선언을 참조하므로, `typedef Models = List<Model>`을 쓰는 곳이 있으면 `Model`이 도달한다. typedef로 질의하면 `notFound`이고, 쓰이지 않는 typedef는 보고되지 않으며, 쓰이지 않는 typedef 본문에서만 참조되는 선언은 미도달로 보고된다. 대표 라이브러리가 export한 typedef는 그 대상을 공개 API로 보존한다.
- 대표 라이브러리가 export한 선언은 소비자가 그 선언을 거쳐 닿는 같은 패키지의 선언(상위 타입과 그 공개 멤버, 공개 시그니처의 타입)도 고정점까지 공개 API로 보존한다. `--closed-app`은 export한 선언과 함께 이것도 뺀다. `dartograph.yaml`·analyzer 플러그인 클래스·builder factory의 보존은 먼저 적용되어 `--closed-app`에서도 남는다.
- 상속 멤버를 재정의한 멤버(`@override` 유무와 무관)는 상위의 getter·setter를 구현하는 인스턴스 필드(`@override final String message;`)를 포함해 보존 루트다. 상위 타입이나 프레임워크를 거친 디스패치 호출은 그래프 간선이 아니기 때문이다. 그래서 `build()`를 재정의한 미사용 위젯처럼 이런 멤버만이 살리는 클래스는 `dead`가 보고하지 않는다. `dead --report-override-only`가 이런 선언을 info 심각도로 나열한다. SDK의 JSON 인코더가 부르므로 `dead`가 보존하는 `toJson()`만이 살리는 클래스도 함께 나열한다. 상속만으로 상위 타입 계약을 채우는 멤버(`class Both extends BaseImpl implements Contract {}`가 `BaseImpl`에서 받는 `perform()`)도 같은 방식으로 보존된다.
- 동적 호출과 네이티브 동작은 정적 그래프로 완전히 증명할 수 없다. `dynamic`이거나 해석되지 않은 수신자의 메서드 호출·속성 접근·인덱스·연산자·함수 호출은 그 파일에 `source-unresolved-invocations`를 붙인다. 그것이 쓰는 멤버는 여전히 보고될 수 있다.
- 분석 캐시 키는 표준 소스 디렉터리를 덮는다(`lib/build/` 같은 중첩 `build/` 포함. 패키지 루트의 `build/`만 빌드 산출물로 건너뛴다). 상대 import나 `part`로 패키지 루트 밖, 숨김 디렉터리, 루트 `build`의 파일을 읽으면 키 밖이다. 그때는 결과를 캐시하지 않고 `cache-external-imports:` 한계가 그 파일 수를 센다. 의존이 다시 export하는 패키지 루트 밖 `file:` 라이브러리도 같다. 소스 디렉터리 안에 있는 패키지(`example/pubspec.yaml` 옆)의 `build/`도 빌드 산출물이다. 파일이 키에 들었는지는 경로 모양이 아니라 키가 열거한 파일로 정한다. `lib/.dart_tool/`과 `tool/lib/build/.generated/`는 키 밖이다. 키와 대조하는 것은 읽은 경로다. 그런 자리의 링크는 열거된 파일을 가리켜도 키 밖이고, 로컬 경로 의존에서 열거가 건너뛰는 디렉터리의 파일(`package:dep/.dart_tool/…`)도 키 밖이다. 경로가 가리키는 곳도 키에 든다. 따라간 링크, 건너뛴 중복 링크, `package_config.json`의 패키지 루트와 라이브러리 디렉터리가 링크를 거쳐 닿는 디렉터리다(분석하는 패키지 자신의 `packageUri` 포함). 증분 분석은 바뀐 파일과 그 파일을 import한 쪽을 실제 파일로 맞추므로, 같은 디렉터리를 가리키는 다른 링크로 import한 유닛도 다시 푼다.
- 프로젝트 안 심볼릭 링크는 analyzer처럼 따라가지만, 링크를 거쳐 닿는 디렉터리는 한 번만 읽는다. 여러 링크 경로가 같은 디렉터리로 이어지면 이름순으로 첫 경로만 분석한다. 디렉터리의 실제 위치와 그것을 가리키는 링크 하나는 둘 다 분석하고, 링크 순환에는 들어가지 않는다. 분석 명령·`runtime`·`routes`·`bridges`·`schema`는 건너뛴 경로 수를 `symlink-duplicate-directories:` 한계로 알리고, 그 경로 아래 선언은 그래프에 없다.
- 목록을 읽을 수 없는 디렉터리(권한 거부 등)는 실행 전체를 실패시키지 않고 건너뛴다. 같은 명령들이 건너뛴 경로 수를 `unreadable-directories:` 한계로 알리고, 그 아래 파일은 분석하지 않는다. 수는 경로 기준이라, 링크 별칭으로도 닿는 디렉터리는 경로마다 한 번씩 센다. 그래프 명령은 분석 대상 소스 디렉터리가 닿지 않는 디렉터리(`android/`·`ios/Pods` 등)를 아예 열지 않는다. 다만 `bridges`·`schema`는 패키지 루트 전체를 훑으므로 그런 곳의 잠긴 디렉터리도 센다. 패키지 루트 자체를 읽지 못하면 `Analysis failed: a file or directory could not be read (permission denied).`로 실패한다.
- `bridges`는 `package:flutter/services.dart`의 직접 import만 provenance로 인정한다. Flutter services를 다시 export하는 배럴 경유 사용은 사실에서 제외되고 `flutter-services-reexports` 한계로 보고된다.
- `bridges --events`는 정적으로 식별한 EventChannel의 `receiveBroadcastStream()` 호출을 반환 스트림의 소비 여부와 무관하게 `stream-listen` 사실로 기록한다. 호출 실행·리스너 부착·활성 구독·이벤트 수신을 증명하지 않는다.
- git 조회는 저장소가 설정한 명령을 실행하지 않으므로(보장 참고) git은 작업 트리 원본 내용을 읽고 stat 캐시를 새로 고치지 않는다. 그래서 `--since`와 `affected`는 시각만 바뀐 파일도 변경으로 세고, git-lfs처럼 filter가 정규화하던 파일도 git의 stat 캐시가 낡았으면 변경으로 센다. 신뢰하는 checkout이면 먼저 `git status`를 실행해 stat 캐시를 새로 고친다.
- 부분 클론(promisor 원격이 있는 저장소)에서 git 조회는 없는 객체를 가져오지 않는다. 비교할 이력이 로컬에 없으면 `--since`와 `affected`는 2로 끝나므로 그 이력을 먼저 받는다.
- `impact --format language-traversal`은 저장소 명령을 실행하지 않고 깨끗한 HEAD를 확인할 수 있을 때만 `revision`을 싣는다. stat이 낡은 filter 대상 파일은 수정으로 읽히므로 `revision`을 생략한다. git 서브모듈이 있는 패키지 루트도 서브모듈 안에서 git을 실행하지 않으므로 `revision`을 자동으로 싣지 않고 `revision-unverified:` 한계를 남긴다. 분석한 revision을 기록하려면 `--revision`을 준다.

보장:

- 분석 캐시는 분석 대상 밖의 OS 사용자 캐시(`~/Library/Caches`, `$XDG_CACHE_HOME`/`~/.cache`, `%LOCALAPPDATA%`) 아래 `dartograph/<project-root-hash>`에 둔다. 프로젝트·의존 내용, mtime, 패키지 해석, 적용되는 analysis options(각 패키지의 `analysis_options.yaml`, 없으면 상위 디렉터리에서 가장 가까운 것, 그리고 그것들이 `include:`로 닿는 모든 파일 — 프로젝트 밖 포함), Dart SDK, dartograph가 쓰는 `analyzer`, 분석 revision이 바뀌면 자동으로 무효화된다. Blaze 워크스페이스의 기본 옵션과 1 MiB를 넘는 옵션 파일 안의 `include:`는 키에 들어가지 않는다. 캐시가 없거나 손상돼도 결과는 절대 바뀌지 않고 분석 시간만 더 든다. `--incremental-user-cache`는 파일별 사실 캐시를 같은 디렉터리(`incremental/`, `--workspace`면 `incremental-workspace/`)에 둔다. 분석 대상 안을 가리키는 `--incremental <dir>`는 신뢰하는 저장소에만 쓴다 — 그 캐시는 키가 맞는 사실을 재사용하고, 저장소가 그 자리에 위조한 사실을 커밋해 둘 수 있다. dartograph는 심볼릭 링크·FIFO·소켓이거나 1 GiB를 넘는 사실 캐시 파일을 열지 않고 사실을 다시 해석하며 `incremental-cache-not-read:`를 보고한다.
- 보존 루트가 20개를 넘는 finding은 전체 개수, 앞 20개 샘플, `retentionRootsTruncated: true`를 기록해 출력을 제한한다. 근거가 잘렸다는 사실은 절대 숨기지 않는다.
- git 조회(`--since`, `affected`와 MCP `since`, `impact --format language-traversal`의 깨끗한 HEAD `revision`, `--record` 원장의 commit)는 분석 대상 저장소나 사용자 git 설정이 정한 명령을 실행하지 않는다. 호출마다 설정된 filter 드라이버(`clean`·`smudge`·`process`)와 `core.fsmonitor`를 끄고, git이 index를 다시 쓰지 않게 하며(쓰면 `post-index-change` 훅이 돈다), 외부 diff와 textconv를 끄고, 서브모듈 안에서 git을 띄우지 않으며, 부분 클론에서는 없는 객체를 promisor 원격에서 가져오지 않게 한다(그 fetch는 `core.sshCommand`나 `remote.<이름>.uploadpack` 같은 원격 전송 설정의 명령을 실행한다). git이 건너뛰게 할 수 없는 두 설정, 곧 이름에 `=`가 들었거나 UTF-8이 아닌 filter 드라이버와 git 2.45 미만에서의 promisor 원격이 있으면 조회를 멈춘다: `--since`와 `affected`는 원인을 알리고 2로 끝나며, 순회 문서는 `revision`을 생략하고 `revision-unverified:` 한계를 달고, 원장 항목에는 commit이 없다.

## 문서

저장소 설계 문서는 한국어로 쓴다.

| 문서 | 내용 |
|---|---|
| [`doc/PRD.md`](doc/PRD.md) | 무엇을·누구를 위해·어디까지·무엇을 하지 않을지 |
| [`doc/PLAN.md`](doc/PLAN.md) | 단계별 계획 |
| [`doc/RESEARCH.md`](doc/RESEARCH.md) | 확인된 사실·확인되지 않은 주장·출처 |
| [`doc/DECISION-analyzer.md`](doc/DECISION-analyzer.md) | analyzer 버전·정점 ID·생성 코드·캐시 결정 |
| [`doc/USAGE.md`](doc/USAGE.md) | 설치·명령·종료 코드·CI 사용법 |
| [`doc/GRAPH-EXCHANGE.md`](doc/GRAPH-EXCHANGE.md) | `bridges` bridge-facts JSON 생산자 스펙 — 필드·조인 키·limitations |
| [`doc/MCP.md`](doc/MCP.md) | MCP 도구·리소스·프롬프트·오류 코드 |
| [`doc/TROUBLESHOOTING.md`](doc/TROUBLESHOOTING.md) | 흔한 실패 양상과 해결 |
| [`doc/COMPETITIVE-ANALYSIS.md`](doc/COMPETITIVE-ANALYSIS.md) | 대체재 조사와 배포된 갭 목록 |

## 기여와 보안

기여 절차: [`CONTRIBUTING.md`](CONTRIBUTING.md). 취약점 제보: [`SECURITY.md`](SECURITY.md). 릴리스 변경점: [`CHANGELOG.md`](CHANGELOG.md), 한국어본은 [`CHANGELOG.ko.md`](CHANGELOG.ko.md).

## 라이선스

MIT. **상업적 사용을 포함해 영구 무료다.** 이것은 이 프로젝트의 기능이지 각주가 아니다 — 약속은 이 README의 첫 화면에 있고, 라이선스를 바꾸지 않겠다는 서약은 `doc/PRD.md`에 기록돼 있다.
