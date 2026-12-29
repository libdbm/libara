/// The time of the operations an editor and a syntax reader spend theirs
/// in, compiled ahead of time and run by `tool/compare.sh`, which sets one
/// version against another.
///
/// Each line gives an operation's name and its best time in microseconds.
/// The best is what other work on the machine disturbs least. Arguments
/// choose the operations whose names contain one of them.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:libara/libara.dart';

import '../example/xml/xml.dart';

/// The value of [result], which must have succeeded.
T value<T>(Result<T> result) => switch (result) {
  Success(:final value) => value,
  Failure(:final message) => throw StateError(message),
};

/// Keeps results from being optimized away.
Object? sink;

/// The range of [length] from [start].
Range range(int start, int length) => value(Range.create(start, length));

/// A word at [start] of [length].
ARange word(int start, int length) => value(
  ARange.create(start, length, attributes: {'type': Str(Text.of('w'))}),
);

/// The XML grammar, with the time spent in it.
final class Timed implements Grammar<int> {
  /// The time spent in the grammar.
  final watch = Stopwatch();
  final _grammar = const XML();

  R _time<R>(R Function() call) {
    watch.start();
    final result = call();
    watch.stop();
    return result;
  }

  @override
  int get depth => _grammar.depth;

  @override
  Derived derive(Layered<int> document, int layer, Range region) =>
      _time(() => _grammar.derive(document, layer, region));

  @override
  Range affected(Layered<int> document, int layer, Range changed) =>
      _time(() => _grammar.affected(document, layer, changed));

  @override
  Result<Derivation<int>> edit(Layered<int> document, Edit<int> change) =>
      _time(() => _grammar.edit(document, change));

  @override
  Result<Change<int>> valid(Layered<int> document, Edit<int> change) =>
      _grammar.valid(document, change);

  @override
  List<int> escaped(List<int> text, {bool raw = false}) =>
      _grammar.escaped(text, raw: raw);

  @override
  Crossing crossing(Layered<int> document, int layer, ARange range) =>
      _grammar.crossing(document, layer, range);
}

void main(List<String> arguments) {
  bool chosen(String name) => arguments.isEmpty || arguments.any(name.contains);

  /// Prints the best time of [run], less what [less] took of it.
  void bench(String name, Object? Function() run, {Stopwatch? less}) {
    if (!chosen(name)) {
      return;
    }
    final clock = Stopwatch()..start();
    var warm = 0;
    while (clock.elapsedMilliseconds < 80 || warm < 2) {
      sink = run();
      warm++;
    }
    final batch = max(1, warm * 1000 ~/ max(1, clock.elapsedMicroseconds));
    var best = double.infinity;
    var samples = 0;
    clock
      ..reset()
      ..start();
    while (clock.elapsedMilliseconds < 220 || samples < 3) {
      less?.reset();
      final watch = Stopwatch()..start();
      for (var index = 0; index < batch; index++) {
        sink = run();
      }
      watch.stop();
      final time =
          (watch.elapsedTicks - (less?.elapsedTicks ?? 0)) *
          1e6 /
          watch.frequency /
          batch;
      best = min(best, time);
      samples++;
    }
    stdout.writeln('$name\t${best.toStringAsFixed(3)}');
  }

  final source = 'The quick brown fox jumps over it.\n' * 3000;
  final text = Text.of(source);
  final x = Text.of('x');
  final plain = Document.of(text);
  final marks = [
    for (var index = 0; index < 10000; index++)
      Mark<int>(word(index * 10, 5 + index % 20)),
  ];
  final document = value(plain.transact(marks));
  final middle = document.length ~/ 2;
  final marker = marks[5000].marker;
  final random = Random(1);
  var aged = document;
  for (var index = 0; index < 4000; index++) {
    final at = random.nextInt(aged.length - 1);
    aged = value(
      aged.apply(index.isEven ? Insert(at, x) : Delete(range(at, 1))),
    );
  }

  bench('A insert, no ranges', () => plain.apply(Insert(middle, x)));
  bench('A insert', () => document.apply(Insert(middle, x)));
  bench('A insert, aged', () => aged.apply(Insert(middle, x)));
  bench('A delete', () => document.apply(Delete(range(middle, 1))));
  bench('A replace', () => document.apply(Replace(range(middle, 5), x)));
  final fresh = word(middle, 9);
  bench('A mark', () => document.apply(Mark(fresh)));
  bench('A unmark', () => document.apply(Unmark(marker)));
  int walk(Document<int> document) {
    var sum = 0;
    for (final item in document.items) {
      sum += item;
    }
    return sum;
  }

  bench('A walk', () => walk(document));
  bench('A walk, aged', () => walk(aged));
  bench('A slice', () => document.slice(middle, 1000));
  final wide = range(middle, 1000);
  bench('A overlapping', () => document.overlapping(wide));
  bench('A within', () => document.within(wide));
  bench('A mark 10,000', () => plain.transact(marks));

  bench('B Text.of', () => Text.of(source));
  bench('B Document.of', () => Document.of(text));
  bench('B markers', () => document.markers);
  bench('B compact', document.compact);
  bench(
    'B move',
    () => document.apply(
      Move(range(middle, 100), 10),
      crossing: (_) => Crossing.clamp,
    ),
  );
  final format = JSONFormat(textFormat);
  if (['B json encode', 'B json decode'].any(chosen)) {
    final json = value(format.encode(document));
    final written = jsonDecode(jsonEncode(json));
    bench('B json encode', () => format.encode(document));
    bench('B json decode', () => format.restore(written));
  }
  final words = regex(RegExp('[a-z]+'));
  bench('B regex', () => words(text));
  final selector = value(Selector.parse('w > w', type: 'type'));
  bench('B select', () => document.select(selector));
  final changed = value(
    document.apply(Replace(range(middle, 50), Text.of('changed here'))),
  );
  bench('B edits', () => edits(document, changed));

  if (['B replica receive', 'B replica paste', 'C commit'].any(chosen)) {
    var alice = value(Replica.create<int>('alice'));
    final Operation<int> first;
    (alice, first) = value(alice.commit([Insert(0, text.slice(0, 4000))]));
    var bob = value(Replica.create<int>('bob'));
    (bob, _) = value(bob.receive(first));
    final (_, late) = value(bob.commit([Insert(100, x)]));
    final (ahead, _) = value(alice.commit([Insert(2000, x)]));
    final pasted = text.slice(0, 1000);
    bench('B replica receive', () => ahead.receive(late));
    bench('B replica paste', () => alice.commit([Insert(2000, pasted)]));
    bench('C commit', () => alice.commit([Insert(2000, x)]));
  }

  bench('C resolve', () => document.resolve(marker));
  bench('C at', () => document.at(middle));
  bench('C update', () => document.apply(Update(marker, const {})));
  final coordinates = Coordinates.of(document);
  bench('C place', () => coordinates.place(middle));

  if ([
    'A layered keystroke, library',
    'A layered wide, library',
    'T layered end of text, total',
    'A layered transact 20, library',
    'A layered markers',
    'A layered span',
    'A layered span 20',
    'T layered keystroke, total',
    'T layered transact 20, total',
    'T layered open, total',
    'T layered open, library',
    'C layered extent',
  ].any(chosen)) {
    final buffer = StringBuffer('<doc>');
    var at = 0;
    for (var index = 0; index < 10000; index++) {
      if (index == 5000) {
        at = buffer.length + 5;
      }
      buffer.write('<p>text $index</p>');
    }
    buffer.write('</doc>');
    final markup = Text.of(buffer.toString());
    final timed = Timed();
    final layered = value(Layered.of(markup, timed));
    final key = Edit<int>(1, Insert(at, x));
    final keys = [
      for (var index = 0; index < 20; index++)
        Edit<int>(1, Insert(at + index, x)),
    ];
    final tops = layered.markers(layered.depth);
    final top = tops[tops.length ~/ 2].$1;
    final all = range(0, 40000);
    final some = range(20000, 20);
    bench('A layered keystroke, library', () {
      return layered.apply(key);
    }, less: timed.watch);
    // Into an empty element among many, which derives them all again.
    final siblings = '<p>text</p>' * 100;
    final wide = value(
      Layered.of(Text.of('<doc>$siblings<p></p>$siblings</doc>'), timed),
    );
    final empty = Edit<int>(1, Insert(5 + siblings.length + 3, x));
    bench('A layered wide, library', () {
      return wide.apply(empty);
    }, less: timed.watch);
    // At the end of an element's text, where most typing is.
    final last = Edit<int>(1, Insert(5 + siblings.length - 4, x));
    bench('T layered end of text, total', () => wide.apply(last));
    bench('A layered transact 20, library', () {
      return layered.transact(keys);
    }, less: timed.watch);
    bench('A layered markers', () => layered.markers(2));
    bench('A layered span', () => layered.span(2, all));
    bench('A layered span 20', () => layered.span(2, some));
    bench('T layered keystroke, total', () => layered.apply(key));
    bench('T layered transact 20, total', () => layered.transact(keys));
    bench('T layered open, total', () => Layered.of(markup, timed));
    bench('T layered open, library', () {
      return Layered.of(markup, timed);
    }, less: timed.watch);
    bench('C layered extent', () => layered.extent(layered.depth, top));
  }
}

/// The item format for code points, `text`, under a name of its own here.
final textFormat = text;
