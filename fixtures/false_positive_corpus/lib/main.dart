import 'callables.dart';
import 'contracts.dart';
import 'enums.dart';
import 'model.dart';
import 'operators.dart';
import 'patterns.dart';
import 'traits.dart';

void main() {
  routeFactory('/settings');
  User.fromJson(const {'name': 'Ada'}).toJson();
  MixedFeature().label.decorated;
  // enum을 `.values`로만 소비한다. 개별 상수를 직접 참조하지 않아도, enum이
  // 도달 가능하면 상수도 보존돼야 한다(오탐 회귀).
  for (final level in TelemetryLevel.values) {
    print(level.name);
  }
  // 연산자를 연산자 구문으로만 소비한다. `+`·단항 `-`·복합 대입 `-=`는
  // 식별자가 아닌 토큰 참조라 사용 간선이 빠져 dead로 잘못 보고됐었다(오탐 회귀).
  print((Vector(1) + Vector(2)).x);
  print((-Vector(3)).x);
  var walked = Meters(9);
  walked -= Meters(3);
  final writeOnly = WriteOnly();
  writeOnly[0] = 7;
  print('$walked ${writeOnly.cells}');
  // callable 객체를 이름 없이 호출(`validator('x')`)하거나 함수 타입으로
  // tear-off하면 암묵 `call`만 쓰인다. 식별자 간선이 없어 dead로 잘못
  // 보고됐었다(오탐 회귀).
  final validator = Validator();
  final String Function(String) format = Formatter();
  print('${validator('x')} ${format(' y ')} ${IdleCallable().hashCode}');
  // 필드를 객체 패턴(if-case·switch 문·switch 식)으로만 읽는다.
  print(describeReading(Envelope(Reading(-1, 'north', 0))));
  // 구현이 상위 클래스·mixin에서 오는 계약과 관계 패턴의 연산자를 쓴다.
  print(runContracts());
}

String routeFactory(String route) => route == '/settings' ? 'settings' : 'home';
