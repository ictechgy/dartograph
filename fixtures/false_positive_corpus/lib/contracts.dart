/// 계약을 구현하는 멤버가 클래스 본문이 아니라 상위 클래스·mixin에서 온다.
/// `Both`·`IntSink`가 구현과 인터페이스를 처음 묶는데, 선언된 멤버의 재정의만
/// 보면 둘을 잇는 것이 없어 계약 타입을 거쳐 실제로 호출되는 구현이 dead로 잘못
/// 보고됐었다(오탐 회귀).
abstract class Contract {
  void perform();
  int get level;
}

class BaseImpl {
  void perform() {}
  int get level => 1;

  // 계약에 없는 멤버는 계속 보고돼야 한다(과보존 방향의 양방향 검증).
  void strayHelper() {}
}

class Both extends BaseImpl implements Contract {}

abstract interface class Sink<T> {
  void send(T value);
}

mixin IntSender {
  void send(int value) {}
}

class IntSink with IntSender implements Sink<int> {}

// 계약과 묶이지 않은 동명 메서드는 계속 보고돼야 한다.
class LooseSender {
  void send(int value) {}
}

/// 관계 패턴(`case > const Version(0)`)으로만 쓰는 연산자다. 연산자는 토큰이라
/// 식별자 간선이 없어 dead로 잘못 보고됐었다(오탐 회귀).
class Version {
  const Version(this.number);

  final int number;

  bool operator >(Version other) => number > other.number;

  // 어떤 패턴·식에서도 쓰지 않는다. 계속 보고돼야 한다.
  bool operator <(Version other) => number < other.number;
}

String runContracts() {
  final Contract contract = Both();
  contract.perform();
  final Sink<int> sink = IntSink();
  sink.send(contract.level);
  final loose = LooseSender();
  return switch (const Version(1)) {
    > const Version(0) => 'newer $loose',
    _ => 'older',
  };
}
