import 'package:libara/src/format/format.dart';
import 'package:libara/src/persistent/command.dart';
import 'package:libara/src/replica/replica.dart';
import 'package:libara/src/sequence/sequence.dart';
import 'package:test/test.dart';

import '../support.dart';

/// What a peer that is broken, or means harm, can send.
void main() {
  final format = OperationFormat(text);

  /// A replica called [id] whose clock always reads [time].
  Replica<int> replica(String id, int time) =>
      Replica.create<int>(id, clock: () => time).unwrap();

  test('an insertion before the start is refused beside another', () {
    final (alice, first) = replica(
      'a',
      100,
    ).commit([Insert(0, Text.of('hello'))]).unwrap();
    final (ahead, _) = alice.commit([Insert(0, Text.of('y'))]).unwrap();
    for (final items in ['x', '']) {
      final sent = Operation<int>(
        const Stamp(110, 0, 'evil'),
        [first.stamp],
        [Insert(-5, Text.of(items))],
        const {},
      );
      for (final held in [alice, ahead]) {
        expect(
          held.receive(sent),
          isA<Failure<Object?>>().having((f) => f.kind, 'kind', Kind.bounds),
        );
      }
    }
  });

  test('no count leaves a replica unable to make a stamp others take', () {
    // The greatest a double holds exactly, one past it, and the greatest
    // integer, as JavaScript reads it.
    for (final count in [
      0xFFFFFFFF,
      9007199254740992,
      int.parse('9223372036854775807'),
    ]) {
      var bob = replica('b', 100);
      var carol = replica('c', 100);
      final sent = Operation<int>(Stamp(100, count, 'evil'), const [], [
        Insert(0, Text.of('z')),
      ], const {});
      if ((bob.receive(sent), carol.receive(sent)) case (
        Success(value: (final one, _)),
        Success(value: (final other, _)),
      )) {
        (bob, carol) = (one, other);
      }
      var last = const Stamp(100, 0, '');
      for (final word in ['1', '2']) {
        final Operation<int> made;
        (bob, made) = bob.commit([Insert(0, Text.of(word))]).unwrap();
        expect(made.stamp.compareTo(last), greaterThan(0));
        last = made.stamp;
        final read = format.decode(format.encode(made).unwrap()).unwrap();
        (carol, _) = carol.receive(read).unwrap();
      }
      expect('${carol.document.items}', '${bob.document.items}');
    }
  });

  test('an operation that gives a marker no key is not written', () {
    expect(
      format.encode(
        Operation<int>(const Stamp(1, 0, 'x'), const [], [
          Unmark(Marker()),
        ], const {}),
      ),
      isA<Failure<Object?>>().having((f) => f.kind, 'kind', Kind.invalid),
    );
  });

  test('a number JSON cannot write is not read as an attribute', () {
    // An integer in JavaScript, and a double elsewhere.
    expect(
      JSONFormat(text).decode({
        'libara': 1,
        'items': 'ab',
        'markers': [
          {
            'id': 0,
            'range': [0, 1],
            'start': 'right',
            'end': 'right',
            'attributes': {'n': double.infinity},
          },
        ],
      }),
      isA<Failure<Object?>>(),
    );
  });
}
