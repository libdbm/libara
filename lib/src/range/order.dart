import 'range.dart';

/// Start order: by start, then by length.
int byStart(Range a, Range b) =>
    a.start != b.start ? a.start - b.start : a.length - b.length;

/// [items] ordered by [compare], those it calls equal left in the order they
/// came: [items] itself where they are in order already, as ranges read from
/// a document mostly are, since a look costs less than a sort.
List<E> stable<E>(List<E> items, int Function(E a, E b) compare) {
  var at = 1;
  while (at < items.length && compare(items[at - 1], items[at]) <= 0) {
    at++;
  }
  if (at >= items.length) {
    return items;
  }
  // Dart's sort is not stable, so ties are broken by where they were.
  final order = List.generate(items.length, (index) => index)
    ..sort((a, b) {
      final by = compare(items[a], items[b]);
      return by != 0 ? by : a - b;
    });
  return [for (final index in order) items[index]];
}

/// How many of [count] places in order, from the first, [holds] is true of:
/// it holds up to some place and not after it. By binary search.
int bisect(int count, bool Function(int index) holds) {
  var (low, high) = (0, count);
  while (low < high) {
    final middle = (low + high) ~/ 2;
    if (holds(middle)) {
      low = middle + 1;
    } else {
      high = middle;
    }
  }
  return low;
}
