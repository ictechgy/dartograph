# GRAPH-EXCHANGE — dartograph bridge-facts 생산자 스펙

`dartograph bridges`가 내보내는 `bridge-facts` JSON 문서의 공개 계약이다. 이 문서는
**생산자 측 계약**이다 — dartograph가 어떤 필드를 어떤 의미로 채우는지를 정의한다.
문서를 소비해 언어 간 채널을 조인하는 계약(여러 문서의 `project`·`channel`·`method`
정확 일치 규칙)의 정본은 isthmus의
[GRAPH-EXCHANGE](https://github.com/ictechgy/isthmus/blob/main/docs/GRAPH-EXCHANGE.md)다.

핵심 경계: bridge-facts는 **소스에서 관측된 사실**이지 실행 증명이 아니다.
`method-invoke`가 있다고 그 호출이 실행된다는 증명이 아니고, 채널 이름이 같다고 두
플랫폼이 실제로 통신한다는 인과 증명도 아니다. 조인은 관측된 문자열의 일치다.

이름은 리터럴 외에 스캔 목록 안의 최상위 `const` 문자열도 따라간다. 상대 import와
스캔 루트 `pubspec.yaml`의 자기 패키지 import, prefix·show/hide·export 경로의 선언
신원을 사용한다. 같은 선언을 여러 경로로 내보낸 경우는 하나로 보지만 서로 다른
동명 선언은 값이 같아도 모호하다. 한 라이브러리의 중복 최상위 선언도 해당 이름만
미해석으로 남긴다. 정상 getter/setter 쌍은 중복 선언으로 세지 않는다.
상수 별칭·괄호·문자열 `+`·인접 리터럴만 계산하며
대상 코드나 초기화 함수를 실행하지 않는다. 지역 선언·파라미터·필드의 가림을 유지한다.

이는 컴파일러의 전체 namespace 해석이 아니다. 스캔 밖 상대 경로, 명시 prefix/show의
미검증 import, 조건부·deferred import, mutable/final 초기값, part를 가진 라이브러리,
구문 오류·상수 순환은 확정값으로 쓰지 않는다. 광범위 외부 package/dart import는
해당 namespace를 검사하지 못했다는 `constant-imports-unresolved`를 남긴다. 이 경우
`dynamic: false`는 스캔한 선언으로부터 얻은 리터럴이며 컴파일 성공·외부 이름 충돌의
부재를 증명하지 않는다. 기존 Flutter services provenance 한계도 별도로 유지된다.

해석 예산은 라이브러리 4096개, 선언·지시문 100000개, 단계 250000회,
참조/표현식 깊이 64, 문자열 65536 UTF-16 code unit, 보관한 전체 리터럴
4194304 code unit이다. 예산을 넘긴 이름은
dynamic으로 남기고 `constant-resolution-limit`를 알린다. 테스트 소스와 mock에
나타난 채널 생성도 위치를 가진 소스 사실로 보존하며 production 등록 증거로 바꾸지 않는다.

## 문서 봉투

`bridges --format json`이 출력하는 최상위 객체다. JSON 키는 재귀적으로 코드포인트
사전순 정렬이고 들여쓰기 2칸, 마지막 줄개행으로 끝난다.

| 키 | 타입 | 의미 |
|---|---|---|
| `format` | string | 항상 `"bridge-facts"` |
| `version` | int | `1`(MethodChannel) 또는 `2`(--messages/--events) |
| `tool` | object | `{"name": "dartograph", "version": "<semver>"}` — 낸 도구와 버전 |
| `generatedAt` | string | UTC ISO-8601 밀리초 — 문서 추출 시각이라 출력 결정성 대상이 아니다 |
| `platform` | string | 항상 `"dart"` |
| `target` | string\|null | 사실이 하나라도 있으면 `"flutter"`, 없으면 `null` |
| `project` | string | 조인 키 — 같은 조인에 들어가는 모든 문서가 문자열 정확 일치해야 한다 |
| `transport` | string | version 2만: `"basic-message-channel"` 또는 `"event-channel"` |
| `facts` | array | 아래 fact 객체 목록 — 결정적 정렬 |
| `limitations` | array | 분석 한계 문자열 목록 |

`generatedAt`은 파일 수정 시각이나 compiler index 시각이 아니다. v1·v2 공유 계약의
선택적 `sourceModifiedAt`은 읽은 source의 최신 filesystem mtime을 관찰했을 때만 쓰며,
dartograph는 현재 이 값을 측정하지 않으므로 생략한다. 오래된 archive mtime을 추출 시각으로
바꾸거나, 추출 시각을 앱 빌드·실행·분석 완전성의 근거로 해석하지 않는다.
[kartograph 0.12.0 이하](https://github.com/ictechgy/kartograph/blob/v0.12.0/index/src/main/kotlin/dev/kartograph/index/BridgeFactScanner.kt)의
기본 `generatedAt`은 source mtime이므로 생산자 간 시각 차이를
곧바로 빌드 노후화로 해석하지 않는다. 소비자가 producer 버전으로 시각을 추측해 교체해서도 안 된다.

## Fact 객체

| 키 | 타입 | 의미 |
|---|---|---|
| `kind` | string | 아래 종류 표 |
| `channel` | string | 정적으로 해석된 채널 이름. 동적이면 원래 표현식 텍스트 |
| `method` | string? | 메서드 이름(v1 `method-invoke`만 해당). 없으면 키 자체가 없다 |
| `dynamic` | bool | 채널·메서드 이름을 정적으로 해석하지 못했으면 `true` |
| `channelPrefix` | string? | `dynamic` 채널에서 AST가 증명한 비어 있지 않은 선행 literal interpolation — 후보 근거일 뿐 완전한 런타임 주소가 아니다 |
| `symbol` | string? | 감싸는 선언의 어휘적 `Class.member` 이름 — 컴파일러 USR이 아니다. 귀속을 지원하지 않는 선언에서는 키가 없다 |
| `location` | object | `{"path": <프로젝트 상대 경로>, "line": <1-based>, "column": <1-based UTF-8 byte column>}` |

### 종류와 버전

| version | 명령 | `kind` | `transport` |
|---|---|---|---|
| 1 | `bridges` (기본) | `channel-create`, `method-invoke` | (키 없음) |
| 2 | `bridges --messages` | `message-send` | `basic-message-channel` |
| 2 | `bridges --events` | `stream-listen` | `event-channel` |

- `--messages`와 `--events`는 서로 다른 문서다 — 함께 쓰면 usage(64), 두 문서가
  필요하면 두 번 실행한다.
- `message-send`는 실제 `send` 호출만 센다 — 채널 생성·MethodChannel의 `method`
  필드를 만들지 않는다.
- `stream-listen`은 정적으로 식별된 `receiveBroadcastStream` 호출을 반환 스트림의
  소비 여부와 무관하게 기록한다 — 호출 실행·리스너 부착·활성 구독·이벤트 수신의
  증명이 아니다.

### 정렬

`facts`는 `location.path` → `kind` → `channel:method` 순으로 정렬된다. `generatedAt`
을 제외한 모든 필드는 같은 입력에 같은 바이트를 낸다.

## `project` 조인 키

조인은 `project` 문자열의 **정확 일치**(fail-closed)다 — 어긋나면 조인되지 않는다.
기준 결정 우선순위:

1. `--project <shared-root>` — 스캔 범위는 `<package-root>` 그대로지만 `project`와
   `location.path`가 `<shared-root>` 기준이 된다(포함 관계·realpath 검증, 아니면 64).
2. pubspec의 `resolution: workspace` — `workspace:` 키를 가진 가장 가까운 조상
   pubspec 디렉터리(pub workspace 루트)를 자동 사용한다.
3. 스캔 루트.

감지 실패는 폴백 + limitation(`pub-workspace-root-not-found`,
`pub-workspace-pubspec-unparsed`, `pub-workspace-member-not-listed`)으로 남긴다.
문서 생산 후 `project`를 손으로 고쳐 쓰는 것은 provenance를 깨므로 금지다.

## limitations

관측 한계는 문서 안에 남는다 — 소비자는 이 목록으로 출력의 공백을 판단한다.

| limitation | 의미 |
|---|---|
| `missing-caller-symbols` | 귀속을 지원하지 않는 선언에서 난 호출 — 위치는 있고 `symbol`은 없다 |
| `empty-bridge-names: N` | 빈 채널·메서드 이름 N건은 그 fact만 건너뛰었다 |
| `dynamic-channel-names: N` / `dynamic-method-names: N` / `dynamic-basic-message-channel-names: N` / `dynamic-event-channel-names: N` | 정적 해석 불가 이름 N건 |
| `invalid-method-invocations: N` | 미귀속·잘못된 형태의 invokeMethod 호출 N건 |
| `unresolved-stream-listens: N` | EventChannel로 입증되지 않은 수신 후보 N건 |
| `unscanned-ffi-interop: N` | dart:ffi·package:jni 계열 import를 가진 소스 N개 — 채널 조인 범위 밖 |
| `flutter-services-provenance-unverified:` | package_config가 `package:flutter/services.dart` 출처를 검증하지 못했다 |
| `flutter-services-reexports: N` | re-export로 들어온 services import N건 — 직접 import만 provenance로 쓴다 |
| `symlink-duplicate-directories: N` | 이미 다른 경로로 읽은 디렉터리로 이어져 훑지 않은 링크 경로 N개 — 같은 소스의 사실은 남은 경로에서 난다 |
| `unreadable-directories: N` | 목록을 읽지 못해(권한 거부 등) 건너뛴 디렉터리 경로 N개 — 그 아래 소스의 사실은 없다 |
| `conditional-flutter-services-imports: N` | 조건부 지시문의 services import N건 |
| `constant-imports-unresolved: N` | 상수 조회 중 검사하지 못한 import/export namespace N개 — 스캔한 선언 신원만 해석했다 |
| `constant-name-conflicts: N` | 서로 양립할 수 없는 중복 최상위 선언 이름 N개 — 다른 이름의 해석은 계속한다 |
| `constant-library-parts-unsupported: N` | part를 합치지 않아 교차 파일 상수 해석에 쓰지 않은 라이브러리 N개 |
| `constant-source-parse-errors: N` | 구문 오류 때문에 정적 상수 근거에서 제외한 소스 N개 |
| `constant-resolution-limit` | 고정된 상수 해석 예산을 넘긴 이름은 dynamic으로 남았다 |
| `pub-workspace-*` | workspace 감지 폴백 — `project` 기준이 스캔 루트로 내려갔다 |

## 예제

```json
{
  "facts": [
    {
      "channel": "com.example/camera",
      "dynamic": false,
      "kind": "channel-create",
      "location": {
        "column": 17,
        "line": 3,
        "path": "lib/camera_bridge.dart"
      },
      "symbol": "CameraBridge.channel"
    },
    {
      "channel": "com.example/camera",
      "dynamic": false,
      "kind": "method-invoke",
      "location": {
        "column": 12,
        "line": 7,
        "path": "lib/camera_bridge.dart"
      },
      "method": "takePhoto",
      "symbol": "CameraBridge.capture"
    },
    {
      "channel": "prefix + suffix",
      "channelPrefix": "com.example/",
      "dynamic": true,
      "kind": "method-invoke",
      "location": {
        "column": 5,
        "line": 15,
        "path": "lib/dynamic.dart"
      },
      "method": "ping"
    }
  ],
  "format": "bridge-facts",
  "generatedAt": "2026-09-18T09:30:00.000Z",
  "limitations": [
    "missing-caller-symbols: some invocations have source locations but no supported enclosing declaration name"
  ],
  "platform": "dart",
  "project": "camera-app",
  "target": "flutter",
  "tool": {
    "name": "dartograph",
    "version": "0.14.0"
  },
  "version": 1
}
```

대응하는 소스:

```dart
import 'package:flutter/services.dart';

class CameraBridge {
  static const channel = MethodChannel('com.example/camera');

  Future<void> capture() => channel.invokeMethod('takePhoto');
}
```

- 두 fact가 같은 `channel`을 공유한다 — isthmus는 이 문자열과 `project`로 네이티브
  측 문서와 조인한다.
- 세 번째 fact는 `dynamic: true`다 — `channel`은 원래 표현식 텍스트이고
  `channelPrefix`가 후보 근거다. 이 채널이 `com.example/...`로 조인된다는 보장은
  없다(런타임 주소가 아니다).
- `symbol`이 없는 fact는 `missing-caller-symbols`로 집계된다 — 사실을 버리지
  않는다.

## persistence 문서 (`schema`)

`dartograph schema --format json`은 같은 봉투의 버전 1 문서를 isthmus persistence
도메인(코드가 SQL 스키마 객체를 이름으로 참조하는 경계)용으로 낸다. 조인·진단 규칙의
정본은 isthmus GRAPH-EXCHANGE의 `target: "persistence"` 절이다.

- `platform`은 `"dart"`, 사실이 있으면 `target`은 `"persistence"`, 없으면 `null`이다.
  `transport`는 없다. 이 문서는 bridge 도메인의 호출 측 요건을 채우지 않는다.
- 모든 fact의 `kind`는 `relation-use`다. `channel`은 코드에 쓰인 관계 이름(한정·비한정
  그대로, 인용 부호 제거)이고, `method`가 있으면 그 관계의 컬럼 이름이다. 컬럼 사실은
  관계 사실을 함축하지 않으므로 관계 사실을 따로 낸다.
- SQL 텍스트에서 아래 세 경우의 이름은 관계가 아니므로 사실로 내지 않는다. persistence
  생산자 계열의 공통 규칙과 공통 사례를 따르며, isthmus 적합성 벡터 `sql-relations`로
  고정될 예정이다. 이 자리는 관계 피연산자가 아니라서 `dynamic-relation-names`의 미해석
  피연산자로도 세지 않는다(`EXTRACT(EPOCH FROM ?)`, `IS DISTINCT FROM @kind`).
  - **R1 함수 인자 안의 `FROM`**: `(` 바로 앞이 절 키워드가 아닌 비인용 이름(함수
    이름)이고 그 괄호의 첫 토큰이 `SELECT`·`WITH`·`VALUES`가 아니면, 그 괄호를 가장
    안쪽으로 둔 `FROM`은 관계를 열지 않는다 — `EXTRACT(YEAR FROM created_at)`,
    `TRIM(BOTH ' ' FROM name)`, `SUBSTRING(name FROM 2 FOR 3)`. 하위 질의 괄호
    (`FROM (SELECT …)`, `IN (SELECT …)`, `ANY (SELECT …)`)와 CTE 본문
    (`AS MATERIALIZED (DELETE FROM t …)`) 안의 `FROM`은 그대로 관계를 연다.
  - **R2 CTE 이름**: 문장(`;`로 나뉜 구간)마다
    `WITH [RECURSIVE] name [(cols)] AS [NOT] [MATERIALIZED] (`와
    `, name [(cols)] AS [NOT] [MATERIALIZED] (`의 이름을 모은다. 같은 문장의 한정자 없는
    피연산자가 그 이름이면 내지 않는다. 비인용 이름끼리는 대소문자를 무시하고 인용 이름은
    그대로 비교한다. 한정 이름(`s.recent`)과 다른 문장의 이름은 그대로 낸다. 문장
    단위라 CTE와 같은 이름의 실제 테이블을 그 문장에서 읽어도(CTE 본문 안의 참조나
    `INSERT INTO`의 대상) 내지 않는다.
  - **R3 `IS [NOT] DISTINCT FROM`**: 이 비교 연산자의 `FROM`은 관계를 열지 않는다.
  - 판정 단어는 대소문자를 보지 않는다. 게이트 없는 대문자 리터럴의 대문자 조건은 관계
    키워드의 발화에만 적용된다.
- 이름 escape: SQL 텍스트와 API 인자의 `.`는 한정자다. 인용 식별자 안의 `.`와 drift
  `tableName`·floor `tableName`처럼 한 식별자로 주어진 이름의 `.`는 `%2E`, `%`는
  `%25`로 escape한다. escape는 관계 이름(`channel`)의 세그먼트에만 한다. 컬럼 이름
  (`method`: floor `@ColumnInfo(name:)`, drift `.named(…)`, sqflite 컬럼)은 쓴 그대로
  싣는다 — `a.b%`는 `a.b%`이고, 문자 그대로의 `%C3%A4`도 바꾸지 않는다.
- `dynamic: true`의 `channel`은 비리터럴 표현식이나 미해석 SQL의 원문 요약(공백 접음,
  최대 160자)이다. 보간 문자열의 선행 literal이 있으면 `channelPrefix`로 싣는다.
- `symbol.qualifiedName`은 bridges와 같은 어휘적 귀속이다. drift 테이블·컬럼과 floor
  엔티티·컬럼 선언 사실은 클래스(`Person`)·멤버(`Person.name`) 이름을 싣는다.
- `symbol.usr`는 `routes --role client`와 같은 감싸는 그래프 선언 ID(`dartograph
  impact <package-root>`의 정점 ID)다. 스캔은 구문이고 사실이 난 Dart 파일만 analyzer로
  해석해 찾는다. 신원이 있으면 `qualifiedName`도 ID의 선언 경로로 맞춘다. 생성자·지역
  함수는 그래프 정점이 아니므로 바깥 클래스·메서드에 귀속한다. `.drift` 파일, 그래프가
  색인하지 않는 파일(`lib/`·`bin/`·`test/`·`example/`·`integration_test/` 밖), 해석되지
  않은 선언의 사실은 usr를 싣지 않고 `missing-relation-usrs:`로 센다.
- `location`은 필수이며 bridges와 같은 1-based UTF-8 byte 열이다.

| limitation 접두사 | 뜻 |
|---|---|
| `dynamic-relation-names:` | 정적으로 읽지 못해 동적 사실로 낸 SQL 인자·관계 피연산자 수 |
| `skipped-sql-literals:` | SQL 동사가 있지만 대문자 형태가 아니라 읽지 않은 게이트 없는 리터럴 수 |
| `drift-name-derivation-unverified:` | 파생하지 않은 drift 테이블·컬럼 이름 수와 이유 |
| `non-relational-stores:` | 비SQL 저장소 패키지를 import한 파일 수와 패키지별 분포 |
| `unsupported-db-packages:` | 지원 표면 밖 SQL 패키지를 import한 파일 수와 분포 |
| `missing-relation-symbols:` | 감싸는 선언 이름이 없는 사실 수(`.drift` 파일 포함) |
| `missing-relation-usrs:` | 그래프 선언 ID(`symbol.usr`)가 없는 사실 수 — 체인 전용, trace가 그 사실에서 이어 가지 못한다 |
| `invalid-relation-names:` | 제어 문자가 있어 버린 이름 수 |
| `unreadable-sources:`·`parse-errors:`·`symlink-escape:` | 파일 수준 관측 공백 |
| `symlink-duplicate-directories:` | 이미 다른 경로로 읽은 디렉터리로 이어져 훑지 않은 링크 경로 수 — 같은 소스의 사실은 남은 경로에서 난다 |
| `unreadable-directories:` | 목록을 읽지 못해(권한 거부 등) 건너뛴 디렉터리 경로 수 — 그 아래 소스의 사실은 없다 |

## http 문서 (`routes --role client`)

`dartograph routes --role client`는 같은 봉투의 버전 1 문서를 isthmus http 도메인
호출 측으로 낸다. 정본은 isthmus GRAPH-EXCHANGE의 "HTTP 경계" 절이고, dartograph의
라이브러리 규칙·검증은 [HTTP-ROUTES.md](HTTP-ROUTES.md)에 있다.

- `target`은 사실이 0건이어도 `"http"`다(roles가 있는 0건 문서는 "스캔했으나 호출
  없음"). `roles: ["client"]`, `sourceSets.tests`는 필수로 싣고, `--service`가 있으면
  문서 `service`를 싣는다.
- 모든 fact의 `kind`는 `route-call`이다. `method`(모르면 생략하고 `methodDynamic: true`),
  `channel`(정규 경로 템플릿, dynamic이면 `null`), `pathAnchor`(`root`·`base`)와 선택
  `authority`·`baseRef`·`service`·`channelPrefix`·`queryTailStripped`·`maskedSegments`·
  `testSource`를 싣는다.
- `symbol.usr`는 호출을 감싸는 선언의 dartograph 그래프 ID(`impact`와 같은 id 공간)이고
  `qualifiedName`은 그 ID의 `::` 뒤다. 해석하지 못한 선언은 usr 없이 어휘적 이름만 싣고
  `missing-route-usrs:`로 센다.
- `location`은 호출식 시작(retrofit.dart·chopper는 메서드 어노테이션)의 1-based UTF-8
  byte 열이다.

`impact --format language-traversal`은 bridge-facts가 아니라 isthmus
`language-traversal` v1 문서다(`format: "language-traversal"`). 필드와 근거 등급은
[HTTP-ROUTES.md](HTTP-ROUTES.md#impact---format-language-traversal)에 있다.

## 소비자 지침

- `project`·`channel`·`method`는 문자열 정확 일치로만 비교한다 — 정규화·대소문자
  변환·`project` 재작성은 provenance를 깬다.
- `dynamic: true`인 fact는 조인에서 제외하거나 `channelPrefix`로 후보만 제시한다 —
  표현식 텍스트를 실제 채널명으로 착각하지 않는다.
- `limitations`가 비어 있지 않으면 관측 공백이 있을 수 있다 — `dynamic-*-names`와
  `unscanned-ffi-interop`은 조인이 못 보는 경계를 나타낸다.
- `version`·`transport`를 확인해 문서 종류를 구분한다 — v1과 v2는 같은 조인에서도
  다른 transport 계약이다.

## 자매 소비자 확장 (개발)

isthmus의 개발 계약에는 `transport: "react-native-event"`인 별도 v2 문서가 추가된다.
구독 측 `event-listen`은 isthmus JS 추출기, 네이티브 `event-emit`은 cartograph(Swift)/kartograph(Kotlin)가
생산한다. dartograph의 `--events`는 계속 Flutter EventChannel의 `stream-listen`만 내며,
RN 이벤트를 Dart 사실로 만들거나 두 transport를 섞지 않는다. Dart 생산 필드는 바뀌지 않는다.

`retentions --for kartograph`는 기존 Dart 호출 근거와 실제 JVM 식별자를 가진 Kotlin
수신 사실을 결합한다. ObjC 보존에는 실제 Clang USR과 이를 그래프에 포함하는 cartograph
개발 빌드가 필요하다. 이는 자매 도구의 개발 기능이며 dartograph의 새 발행이 필요하다는
뜻은 아니다. 정본과 배포 상태는 위 isthmus GRAPH-EXCHANGE 링크를 따른다.

v2 문서 종류는 `(version, transport)`로 구분한다. RN 문서는 `extract-js --events`와
`bridges --rn-events`로 명시적으로 선택하며, 지원하지 않는 transport는 소비자가 거부한다.
RN 경계는 native→JS 방향이고, 코어 전역 이벤트 이름을 같은 `(project, transport, channel)`
안에서 정확히 비교한다. Expo의 모듈별 이벤트는 이 키에 합치지 않는다. Dart/Flutter와
RN의 보존 근거도 transport별로 분리하며, 네이티브 식별자가 원본 호출 위치를 덮어쓰지 않는다.
매치된 Kotlin/ObjC 선언의 필요한 컴파일러 식별자가 누락되면 보존 문서 생성은 실패한다.
