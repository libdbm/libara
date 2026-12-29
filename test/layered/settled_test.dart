import 'package:libara/src/layered/layered.dart';
import 'package:libara/src/attributed/attributed.dart';
import 'package:libara/src/persistent/command.dart';
import 'package:libara/src/range/range.dart';
import 'package:libara/src/sequence/sequence.dart';
import 'package:test/test.dart';

import '../../example/xml/xml.dart';
import '../support.dart';
import 'listed.dart';

/// [document] after [command] at layer 1, which keeps its invariants.
Layered<int> edited(Layered<int> document, Command<int> command) {
  final next = document.apply(Edit(1, command)).unwrap().document;
  expect(check(next), const Success<void>(null));
  return next;
}

void main() {
  test('a range removed beside one that holds the region is a change', () {
    // Layer 2 is the words and one range over them all; layer 3 each two
    // ranges of layer 2 side by side.
    List<ARange> list(Layered<int> document, int layer) {
      if (layer == 3) {
        return [
          for (var index = 0; index + 1 < document.layer(2).length; index++)
            tagged(index, 2),
        ];
      }
      final text = String.fromCharCodes(document.items.items);
      return [
        for (final word in RegExp('[a-z]+').allMatches(text))
          tagged(word.start, word.end - word.start),
        tagged(0, text.length),
      ];
    }

    Range reach(Layered<int> document, int layer, Range changed) {
      final items = layer == 2
          ? document.items.items.toList()
          : List.filled(document.layer(2).length, 32);
      var (start, end) = (changed.start, changed.end);
      if (start > 0) {
        start--;
      }
      while (start > 0 && items[start - 1] != 32) {
        start--;
      }
      if (layer == 3 && end < items.length) {
        end++;
      }
      while (end < items.length && items[end] != 32) {
        end++;
      }
      return span(start, end - start);
    }

    final grammar = Listed(3, list, reach);
    final document = Layered.of(Text.of('ab cd ef gh'), grammar).unwrap();
    final next = edited(document, Delete(span(3, 2)));
    final fresh = Layered.of(Text.of('ab  ef gh'), grammar).unwrap();
    expect(next.layer(2), fresh.layer(2));
    expect(next.layer(3), fresh.layer(3));
  });

  test('a move to an edge of its own span moves no layer', () {
    final grammar = Listed(
      3,
      (_, layer) =>
          layer == 2 ? [tagged(1, 0), tagged(1, 1), tagged(2, 1)] : const [],
      (_, _, changed) => changed,
    );
    final document = Layered.of(Text.of('abcdef'), grammar).unwrap();
    for (final to in [1, 3]) {
      final next = edited(document, Move(span(1, 2), to));
      expect(next.markers(2), document.markers(2));
    }
  });

  test('a grammar that throws over a crossing range refuses the move', () {
    final grammar = Listed(
      2,
      (_, _) => [tagged(0, 2)],
      (document, _, _) => span(0, document.items.length),
      crosses: () => throw StateError('broken'),
    );
    final document = Layered.of(Text.of('abcd'), grammar).unwrap();
    expect(
      document.apply(Edit(1, Move<int>(span(1, 2), 4))),
      isA<Failure<Object?>>().having(
        (failure) => '${failure.kind} ${failure.message}',
        'failure',
        allOf(contains('invalid'), contains('broken')),
      ),
    );
  });

  group('an annotation keeps the units it covers', () {
    /// The names of the elements [marker]'s annotation at layer 3 covers.
    List<String> names(Layered<int> document, Marker marker) => [
      for (final (held, range) in document.annotations(3))
        if (held == marker)
          for (final (_, element) in document.span(3, range))
            '${element.get('name') ?? element.get('')}',
    ];

    for (final (source, cut, units, kept) in [
      (
        '<a><b>x</b><c>y</c></a>',
        3,
        [(1, 1)],
        [
          ['b'],
        ],
      ),
      (
        '<a><b>x</b><c>y</c></a>',
        3,
        [(1, 1), (2, 1), (1, 2)],
        [
          ['b'],
          ['c'],
          ['b', 'c'],
        ],
      ),
      // Both the element whose tag goes and one in it.
      (
        '<r><a><b>x</b></a><c>y</c></r>',
        3,
        [(2, 1), (2, 2)],
        [
          ['b'],
          ['b', 'c'],
        ],
      ),
    ]) {
      test('$units of $source', () {
        var document = Layered.of(Text.of(source), XML()).unwrap();
        final markers = <Marker>[];
        for (final (start, length) in units) {
          final mark = Mark<Object?>(tagged(start, length));
          markers.add(mark.marker);
          document = document.apply(Edit.annotation(3, mark)).unwrap().document;
        }
        final at = source.indexOf('<a>');
        final next = edited(document, Delete(span(at, cut)));
        expect([for (final marker in markers) names(next, marker)], kept);
        for (final marker in markers) {
          expect(next.gravity(3, marker), document.gravity(3, marker));
        }
      });
    }
  });

  test('a reference cut short is an error, as it is read afresh', () {
    for (final source in ['<a>&amp;</a>', '<a>x&lt;<b/></a>']) {
      final document = Layered.of(Text.of(source), XML()).unwrap();
      final at = source.indexOf(';');
      final next = edited(document, Delete(span(at, 1)));
      final fresh = Layered.of(
        Text.of(source.replaceFirst(';', '')),
        XML(),
      ).unwrap();
      expect(fresh.valid, isFalse);
      expect(next.diagnostics(2), fresh.diagnostics(2));
      expect(
        XML().valid(document, Edit(1, Delete(span(at, 1)))),
        isA<Failure<Object?>>(),
      );
    }
  });

  test('a move that carries an end past a longer range puts them in order', () {
    final document = Layered.of(
      Text.of('abcdefghijklmnopq'),
      const _Following(),
    ).unwrap();
    final (first, _) = document.markers(2).first;
    final next = document
        .apply(Edit(2, Update(first, const {})))
        .unwrap()
        .document;
    expect(check(next), const Success<void>(null));
    expect(next.layer(2).items.toList(), [tagged(0, 10), tagged(0, 14)]);
  });
}

/// Two ranges from the start of the text, whose every structural edit moves
/// the last item of the shorter past the end of the longer.
final class _Following implements Grammar<int> {
  const _Following();

  @override
  int get depth => 2;

  @override
  Derived derive(Layered<int> document, int layer, Range region) =>
      (ranges: [tagged(0, 10), tagged(0, 12)], diagnostics: const []);

  @override
  Range affected(Layered<int> document, int layer, Range changed) =>
      span(0, document.items.length);

  @override
  Result<Derivation<int>> edit(Layered<int> document, Edit<int> change) =>
      Success((
        below: [Edit(1, Move(span(9, 2), 15))],
        created: const [],
        removed: const [],
        updated: const {},
      ));

  @override
  Result<Change<int>> valid(Layered<int> document, Edit<int> change) =>
      kept(document, change);

  @override
  List<int> escaped(List<int> text, {bool raw = false}) => text;

  @override
  Crossing crossing(Layered<int> document, int layer, ARange range) =>
      Crossing.follow;
}
