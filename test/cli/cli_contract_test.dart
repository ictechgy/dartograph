// 테스트마다 진입점을 소스에서 컴파일해 실행하므로 느린 CI 러너에서 기본
// 30초에 가까워질 수 있다.
@Timeout(Duration(minutes: 2))
library;

import 'package:test/test.dart';

import '../support/cli_process_support.dart';

void main() {
  test('help is successful', () async {
    final result = await runDartographProcess(['--help']);

    expect(result.exitCode, 0, reason: processOutput(result));
    expect(result.stdout, contains('Usage: dartograph'));
  });

  test('no arguments print help successfully', () async {
    final result = await runDartographProcess([]);

    expect(result.exitCode, 0, reason: processOutput(result));
    expect(result.stdout, contains('Usage: dartograph'));
  });

  test('findings return exit code 1', () async {
    final result = await runDartographProcess([
      'dead',
      '--format',
      'json',
      'fixtures/false_positive_corpus',
    ]);

    expect(result.exitCode, 1, reason: processOutput(result));
  });

  test('analysis failure returns exit code 2', () async {
    final result = await runDartographProcess([
      'dead',
      '--format',
      'json',
      'fixtures/does-not-exist',
    ]);

    expect(result.exitCode, 2, reason: processOutput(result));
    expect(result.stderr, contains('Analysis failed:'));
  });

  test('invalid usage returns exit code 64', () async {
    final result = await runDartographProcess(['unknown']);

    expect(result.exitCode, 64, reason: processOutput(result));
    expect(result.stderr, contains('Usage: dartograph'));
  });
}
