import 'dart:io';
import 'dart:math';

/// 대상 파일을 임시 파일에 기록한 뒤 원자적 교체로 쓰는 공용 쓰기 경계다.
///
/// 임시 이름은 PID와 무작위 접미사로 예측하기 어렵게 만들고 배타적 생성으로
/// 열어 미리 심어진 파일·심볼릭 링크를 절단하거나 관통하지 못하게 한다 —
/// 그 자리에 무엇이든 존재하면 예외로 실패한다. rename은 대상 자리의
/// 심볼릭 링크를 따라가지 않고 링크 자체를 교체하므로, 신뢰할 수 없는
/// 디렉터리에서의 `--force` 덮어쓰기가 링크 대상 파일을 오염시키지 않는다.
///
/// 보장의 경계는 문서화돼 있다. 배타적 생성의 링크 비관통은 POSIX 속성이고
/// Windows의 CREATE_NEW는 최종 성분의 링크를 따라갈 수 있으므로 접미사
/// 엔트로피가 완화 역할을 한다. 디렉터리 쓰기 권한을 가진 동시 실행
/// 공격자가 임시 파일을 치우고 링크를 심는 적극적 race는 범위 밖이며,
/// 대상까지의 경로 성분(최종 성분 제외)의 심볼릭 링크는 사용자 지정
/// 목적지의 의미로 그대로 따라간다. 부모 디렉터리는 만들지 않는다 —
/// 호출자가 필요하면 미리 만든다.
///
/// 대상이 이미 있으면 그 권한 비트를 임시 파일에 먼저 적용한 뒤 내용을 쓴다
/// (POSIX). 새 임시 파일은 umask 기본값(보통 0644)으로 생기므로, 그대로
/// 교체하면 사용자가 0600으로 좁혀 둔 설정 파일(`.mcp.json`, Codex
/// `config.toml` — 다른 MCP 서버의 토큰이 함께 든다)이 말없이 넓어진다. 권한을
/// 맞추지 못하면 쓰지 않고 [FileSystemException]으로 실패한다. 새로 만드는
/// 대상은 umask 기본값을 따른다.
abstract final class AtomicWrite {
  /// [contents]를 [target]에 원자적으로 기록한다.
  ///
  /// 임시 파일 생성·기록·교체 중 어느 단계가 실패해도 임시 파일을 치우고
  /// 기존 대상 파일은 그대로 유지된다. [tempSuffix]는 배타적 생성 충돌을
  /// 고정해 재현하는 테스트용이다.
  static void stringSync(File target, String contents, {String? tempSuffix}) {
    final temporary = File(_temporaryPath(target, tempSuffix));
    var created = false;
    try {
      temporary.createSync(exclusive: true);
      created = true;
      final mode = _modeToPreserve(target, temporary);
      if (mode != null) {
        _requireChmod(temporary, (executable) {
          return Process.runSync(executable, [mode, temporary.path]).exitCode;
        });
      }
      temporary.writeAsStringSync(contents, flush: true);
      temporary.renameSync(target.path);
      created = false;
    } finally {
      if (created) _cleanUp(temporary);
    }
  }

  /// [contents]를 [target]에 원자적으로 기록한다(비동기).
  ///
  /// 실패 시 임시 파일을 치우고 기존 대상 파일을 유지한다는 계약은
  /// [stringSync]와 같다.
  static Future<void> string(
    File target,
    String contents, {
    String? tempSuffix,
  }) async {
    final temporary = File(_temporaryPath(target, tempSuffix));
    var created = false;
    try {
      await temporary.create(exclusive: true);
      created = true;
      final mode = _modeToPreserve(target, temporary);
      if (mode != null) {
        var applied = false;
        for (final executable in _chmodExecutables) {
          try {
            final result = await Process.run(executable, [
              mode,
              temporary.path,
            ]);
            if (result.exitCode == 0) {
              applied = true;
              break;
            }
          } on ProcessException {
            continue;
          }
        }
        if (!applied) throw _permissionFailure(temporary);
      }
      await temporary.writeAsString(contents, flush: true);
      await temporary.rename(target.path);
      created = false;
    } finally {
      if (created) await _cleanUpAsync(temporary);
    }
  }

  static final Random _random = Random.secure();

  /// PATH보다 고정 경로를 먼저 쓴다. 고정 경로가 없는 시스템만 PATH에서 찾는다.
  static const _chmodExecutables = ['/bin/chmod', '/usr/bin/chmod', 'chmod'];

  /// 기존 [target]의 권한 비트(8진 문자열)다. [temporary]와 같거나 대상이
  /// 없거나 Windows면 null이다. 대상 자리가 링크면 가리키는 파일의 권한이다.
  static String? _modeToPreserve(File target, File temporary) {
    if (Platform.isWindows) return null;
    final existing = FileStat.statSync(target.path);
    if (existing.type != FileSystemEntityType.file) return null;
    final wanted = existing.mode & 0x1ff;
    if (wanted == (FileStat.statSync(temporary.path).mode & 0x1ff)) return null;
    return wanted.toRadixString(8);
  }

  static void _requireChmod(File temporary, int Function(String) run) {
    for (final executable in _chmodExecutables) {
      try {
        if (run(executable) == 0) return;
      } on ProcessException {
        continue;
      }
    }
    throw _permissionFailure(temporary);
  }

  /// 권한을 보존하지 못한 채 교체하면 기존보다 넓은 권한으로 내용이 드러날 수
  /// 있어 쓰기를 포기한다.
  static FileSystemException _permissionFailure(File temporary) =>
      FileSystemException(
        'Cannot preserve the permissions of the existing file',
        temporary.path,
      );

  static String _temporaryPath(File target, String? tempSuffix) =>
      '${target.path}.tmp.$pid.${tempSuffix ?? _randomSuffix()}';

  static String _randomSuffix() =>
      List.generate(16, (_) => _random.nextInt(16).toRadixString(16)).join();

  /// 정리 실패가 원래 실패를 가리지 않게 한다 — 꽉 찬 디렉터리에서는 쓰기와
  /// 정리가 함께 실패하고, 사용자에게는 쓰기 실패가 진단으로 남아야 한다.
  static void _cleanUp(File temporary) {
    try {
      temporary.deleteSync();
    } on IOException {
      // Best-effort cleanup of temporary file.
    }
  }

  static Future<void> _cleanUpAsync(File temporary) async {
    try {
      await temporary.delete();
    } on IOException {
      // Best-effort cleanup of temporary file.
    }
  }
}
