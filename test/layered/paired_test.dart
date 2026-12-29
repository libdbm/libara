import 'dart:math';

import 'package:libara/src/attributed/attributed.dart';
import 'package:libara/src/layered/layered.dart';
import 'package:libara/src/persistent/command.dart';
import 'package:libara/src/range/range.dart';
import 'package:libara/src/sequence/sequence.dart';
import 'package:test/test.dart';

import '../support.dart';

/// The rule: each wanted range keeps the first old one like it that no other
/// keeps, where that comes after the last one kept.
({List<int?> matched, Set<int> gone}) naive(
  List<(Marker, ARange)> run,
  List<ARange> wanted,
  Range region,
) {
  final free = [
    for (final (index, (_, range)) in run.indexed)
      if (range.within(region)) index,
  ];
  final matched = <int?>[];
  var latest = -1;
  for (final range in wanted) {
    final first = free.where((index) => run[index].$2 == range).firstOrNull;
    final keeps = first != null && first > latest;
    matched.add(keeps ? first : null);
    if (keeps) {
      free.remove(first);
      latest = first;
    }
  }
  return (matched: matched, gone: free.toSet());
}

void main() {
  test('ranges derived again are paired with the old ones by the rule', () {
    final random = Random(5);
    ARange some() => ARange.from(span(random.nextInt(4), random.nextInt(3)), {
      'kind': Str(Text.of('ab'[random.nextInt(2)])),
    });
    int order(ARange a, ARange b) =>
        a.start != b.start ? a.start - b.start : a.length - b.length;
    var kept = 0;
    for (var round = 0; round < 20000; round++) {
      final old = [for (var i = random.nextInt(9); i > 0; i--) some()]
        ..sort(order);
      // The old ones with a few changes, or none.
      final wanted = [...old];
      for (var change = random.nextInt(4); change > 0; change--) {
        if (wanted.isNotEmpty && random.nextBool()) {
          wanted.removeAt(random.nextInt(wanted.length));
        } else {
          wanted.insert(random.nextInt(wanted.length + 1), some());
        }
      }
      wanted.sort(order);
      final run = [for (final range in old) (Marker(), range)];
      final region = span(random.nextInt(2), 3 + random.nextInt(4));
      final (:matched, :gone) = paired(run, wanted, region);
      final expected = naive(run, wanted, region);
      expect(matched, expected.matched, reason: '$old $wanted $region');
      expect(gone, expected.gone, reason: '$old $wanted $region');
      kept += matched.nonNulls.length;
    }
    expect(kept, greaterThan(20000));
  });
}
