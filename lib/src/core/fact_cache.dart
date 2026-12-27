import 'dart:io';

import 'atomic_write.dart';
import 'config_source.dart';

/// 캐시 payload 하나의 읽기 상한이다. 증분 사실 캐시와 같은 1 GiB다 — 큰
/// 프로젝트의 그래프 payload는 수백 MiB에 이를 수 있다.
const factCachePayloadLimit = 1024 * 1024 * 1024;

/// 해석된 사실을 영속 저장하는 교체 가능한 캐시 경계다.
///
/// 캐시 구현은 그래프 의미를 바꾸면 안 된다. 캐시가 없거나 꺼졌을 때 analyzer 작업만
/// 늘어날 뿐 사실은 달라지지 않아야 한다.
abstract interface class FactCache {
  /// analyzer 신원과 내용으로 만든 [key]의 직렬화된 사실을 읽는다.
  Future<String?> read(String key);

  /// analyzer 신원과 내용으로 만든 [key]에 직렬화된 [payload]를 저장한다.
  Future<void> write(String key, String payload);
}

/// 캐시 파일 이름으로 쓰는 SHA-256 hex 키 패턴이다. 키 검증마다 컴파일하지
/// 않게 상단에서 한 번 만든다.
final _cacheKeyPattern = RegExp(r'^[a-f0-9]{64}$');

/// 디렉터리 하나에 사실 payload를 원자적으로 저장하는 기본 캐시다.
final class FileFactCache implements FactCache {
  /// 캐시 파일을 둘 [directory]를 지정한다.
  const FileFactCache(this.directory);

  /// 분석 대상 밖의 OS 사용자 캐시에 만든 전용 디렉터리다.
  final Directory directory;

  /// 캐시 항목을 읽는다. 없으면 null이다.
  ///
  /// 정규 파일만 [factCachePayloadLimit]까지 읽는다. 캐시 자리에 놓인 장치·FIFO나
  /// 상한을 넘는 파일, UTF-8이 아닌 내용은 [FormatException]·
  /// [FileSystemException]으로 실패하고, 호출자는 캐시 실패를 미스로 다룬다.
  @override
  Future<String?> read(String key) async {
    final file = _file(key);
    if (!await regularFileExists(file)) return null;
    return readBoundedFile(
      file,
      factCachePayloadLimit,
      tooLargeMessage: 'cache payload exceeds the size limit',
    );
  }

  /// [payload]를 무작위 이름의 배타적 임시 파일에 쓴 뒤 교체한다([AtomicWrite]).
  ///
  /// 고정된 `<키>.tmp.<pid>` 이름은 같은 프로세스의 동시 쓰기(MCP 세션)가 한 임시
  /// 파일을 나눠 쓰게 하고, 그 자리에 미리 놓인 링크를 따라가 쓴다.
  @override
  Future<void> write(String key, String payload) async {
    final file = _file(key);
    await directory.create(recursive: true);
    await AtomicWrite.string(file, payload);
  }

  File _file(String key) {
    if (!_cacheKeyPattern.hasMatch(key)) {
      throw ArgumentError.value(key, 'key', 'must be a SHA-256 hex digest');
    }
    return File('${directory.path}${Platform.pathSeparator}$key.json');
  }
}
