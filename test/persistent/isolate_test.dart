@TestOn('vm')
library;

import 'dart:isolate';

import 'package:libara/src/persistent/command.dart';
import 'package:libara/src/persistent/document.dart';
import 'package:libara/src/sequence/sequence.dart';
import 'package:test/test.dart';

import '../support.dart';

/// A document of 40 ranges, whose markers are the first its isolate makes.
Document<int> made() => Document.of(Text.of('a' * 50)).transact([
  for (var index = 0; index < 40; index++) Mark<int>(tagged(index, 2)),
]).unwrap();

void main() {
  test('a marker is not found by one from another isolate like it', () async {
    // Each isolate counts its own markers, so these share their numbers.
    final document = await Isolate.run(made);
    final theirs = [for (final (marker, _) in document.markers) marker];
    final mine = _held.sublist(0, theirs.length);
    expect(
      {for (final marker in mine) marker.sequence}
          .intersection({for (final marker in theirs) marker.sequence}),
      isNotEmpty,
    );
    for (final marker in mine) {
      expect(document.resolve(marker), isNull);
      expect(document.apply(Unmark(marker)), isA<Failure<Object?>>());
    }
    // Both the many and the few, which are found in different ways.
    expect(document.resolveAll(mine), everyElement(isNull));
    expect(document.resolveAll(mine.sublist(0, 1)), [null]);
    expect(document.resolveAll(theirs), everyElement(isNotNull));
  });

  test('markers alike from two isolates are each resolved as itself', () async {
    final theirs = [
      for (final (marker, _) in (await Isolate.run(made)).markers) marker,
    ];
    final (document, mine) = _alike(theirs);
    final ranges = [for (final marker in mine) document.resolve(marker)];
    final nothing = List.filled(theirs.length, null);
    expect(document.resolveAll([...mine, ...theirs]), [...ranges, ...nothing]);
    expect(document.resolveAll([...theirs, ...mine]), [...nothing, ...ranges]);
  });

  test('a marker whose number another has is refused', () async {
    final theirs = [
      for (final (marker, _) in (await Isolate.run(made)).markers) marker,
    ];
    final (document, mine) = _alike(theirs);
    expect(
      document.apply(Mark<int>.of(theirs.first, tagged(0, 1))),
      isA<Failure<Object?>>().having((f) => f.kind, 'kind', Kind.invalid),
    );
    expect(
      Document.of(Text.of('abc')).transact([
        Mark<int>.of(mine.first, tagged(0, 1)),
        Mark<int>.of(theirs.first, tagged(1, 1)),
      ]),
      isA<Failure<Object?>>().having((f) => f.kind, 'kind', Kind.invalid),
    );
  });
}

/// A document of ranges under markers made here, and those markers, each
/// with the number of the one of [theirs] at its place.
(Document<int>, List<Marker>) _alike(List<Marker> theirs) {
  final mine = [
    for (final their in theirs)
      _held.firstWhere((held) => held.sequence == their.sequence),
  ];
  final document = Document.of(Text.of('a' * 50)).transact([
    for (final (index, marker) in mine.indexed)
      Mark<int>.of(marker, tagged(index, 2)),
  ]).unwrap();
  return (document, mine);
}

/// The first markers this isolate makes.
final _held = [for (var index = 0; index < 200; index++) Marker()];
