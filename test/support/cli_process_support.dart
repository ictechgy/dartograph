import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

/// 이 저장소의 루트다. 작업 디렉터리가 아니라 패키지 해석에서 구한다.
///
/// 테스트 파일들은 한 프로세스의 isolate로 함께 돌고 작업 디렉터리는 프로세스
/// 전역이다. 다른 테스트 파일이 `Directory.current`를 잠깐 바꾸는 동안에는
/// 상대 경로와 상속되는 작업 디렉터리가 저장소 루트가 아니다.
Future<String> packageRootPath() async {
  final library = await Isolate.resolvePackageUri(
    Uri.parse('package:dartograph/dartograph.dart'),
  );
  if (library == null) {
    throw StateError('package:dartograph does not resolve in this isolate');
  }
  return p.dirname(p.dirname(library.toFilePath()));
}

/// 이 저장소의 dartograph CLI를 자식 프로세스에서 [arguments]로 실행한다.
///
/// 자식의 작업 디렉터리는 늘 저장소 루트로 명시한다. 상속에 맡기면 다른 테스트
/// 파일이 작업 디렉터리를 바꾼 순간에 띄운 자식이 그 디렉터리에서 돈다 —
/// pubspec이 없는 곳의 `dart run dartograph`는 인자를 읽기도 전에 종료 코드
/// 255로 끝난다. [arguments]의 상대 경로는 저장소 루트 기준이다.
///
/// 진입점은 `dart run dartograph`가 아니라 소스 파일의 절대 경로로 실행한다.
/// 루트 패키지의 실행 파일은 `dart run`마다
/// `.dart_tool/pub/bin/dartograph/dartograph.dart-<sdk>.snapshot`을 새 파일로
/// 바꿔 쓰므로, 동시에 도는 테스트 파일들이 같은 파일을 다시 쓰지 않게 한다.
Future<ProcessResult> runDartographProcess(List<String> arguments) async {
  final root = await packageRootPath();
  return Process.run(Platform.resolvedExecutable, [
    p.join(root, 'bin', 'dartograph.dart'),
    ...arguments,
  ], workingDirectory: root);
}

/// 종료 코드가 기대와 다를 때 원인을 볼 수 있게 [result]의 출력을 한데 모은다.
String processOutput(ProcessResult result) {
  return 'stdout: ${result.stdout}\nstderr: ${result.stderr}';
}
