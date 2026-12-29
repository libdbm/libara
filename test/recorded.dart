/// Seeded runs over every kind of document, each folded into one number for
/// every ten steps, to compare with recorded results.
library;

import 'dart:convert';
import 'dart:math';

import 'package:libara/libara.dart';

import '../example/xml/xml.dart';
import 'support.dart';

/// A number standing for everything added to it, the same on every
/// platform.
final class Digest {
  int _state = 0x1505;

  /// The number so far.
  int get value => _state;

  /// Adds [text].
  void add(Object? text) {
    for (final unit in '$text;'.codeUnits) {
      _state = (_state * 33 + unit) % 0xFFFFFFFB;
    }
  }
}

/// Markers by the order they were first met, since their own numbers
/// depend on what ran before.
final class _Names {
  final _names = Map<Marker, int>.identity();

  int call(Marker marker) => _names[marker] ??= _names.length;
}

const _gravities = Gravity.values;

/// What a run of [steps] random commands on a document leaves after each
/// tenth of them.
List<int> documents(int seed, int steps) {
  final random = Random(seed);
  final digest = Digest();
  final found = <int>[];
  final names = _Names();
  var document = Document.of(
    Items.of(List.generate(300, (index) => index % 26 + 97)),
    indexed: const ['k'],
  );
  Range any() {
    final start = random.nextInt(document.length + 1);
    return span(start, random.nextInt(min(12, document.length - start) + 1));
  }

  Map<String, Value> attributes() => {
    'n': Num(random.nextInt(5)),
    if (random.nextBool()) 'k': Str(Text.of('v${random.nextInt(3)}')),
  };
  Items<int> items() =>
      Items.of(List.generate(random.nextInt(90), (at) => at + 65));
  Command<int> command() {
    final held = document.markers;
    switch (random.nextInt(held.isEmpty ? 5 : 10)) {
      case 0 || 1:
        return Insert(random.nextInt(document.length + 1), items());
      case 2:
        return Delete(any());
      case 3:
        return Replace(any(), items());
      case 4 || 5 || 6:
        final mark = Mark<int>(
          ARange.from(any(), attributes()),
          start: _gravities[random.nextInt(2)],
          end: _gravities[random.nextInt(2)],
        );
        names(mark.marker);
        return mark;
      case 7:
        return Unmark(held[random.nextInt(held.length)].$1);
      case 8:
        return Update(held[random.nextInt(held.length)].$1, attributes());
      default:
        return Move(any(), random.nextInt(document.length + 1));
    }
  }

  for (var step = 0; step < steps; step++) {
    if (step % 97 == 96) {
      document = document.compact();
    }
    final Result<Document<int>> next;
    if (step % 11 == 10) {
      next = document.transact([
        for (var index = 0; index < 8; index++)
          Mark<int>(
            ARange.from(any(), attributes()),
            end: _gravities[random.nextInt(2)],
          ),
      ]);
    } else {
      next = document.apply(
        command(),
        flatten: random.nextInt(4) == 0,
        crossing: (range) => Crossing.values[range.start % 3],
      );
    }
    switch (next) {
      case Success(:final value):
        document = value;
      case Failure(:final kind, :final message):
        digest.add('$kind ${message.replaceAll(RegExp(r'Marker\(\d+\)'), '')}');
    }
    digest
      ..add(document.version)
      ..add(document.items.join(','));
    void pairs(List<(Marker, ARange)> pairs, {bool ordered = false}) {
      final each = [
        for (final (marker, range) in pairs)
          (range.start, range.length, names(marker), '$range'),
      ];
      if (!ordered) {
        each.sort(
          (a, b) => a.$1 != b.$1
              ? a.$1 - b.$1
              : a.$2 != b.$2
              ? a.$2 - b.$2
              : a.$3 - b.$3,
        );
      }
      digest.add(each);
    }

    pairs(document.markers, ordered: true);
    for (final (marker, _) in document.markers) {
      final gravity = document.gravity(marker)!;
      digest.add('${document.resolve(marker)}${gravity.start}${gravity.end}');
    }
    final region = any();
    final at = random.nextInt(document.length + 1);
    pairs(document.within(region));
    pairs(document.crossing(at));
    pairs(document.having('k'));
    pairs(document.having('n'));
    for (final ranges in [document.at(at), document.overlapping(region)]) {
      digest.add([for (final range in ranges.items) '$range']..sort());
    }
    digest.add(document.slice(region.start, region.length));
    if (document.previous case final previous?) {
      for (final gravity in _gravities) {
        digest.add(document.map(previous, previous.length ~/ 2, gravity));
      }
    }
    if (step % 10 == 9) {
      digest.add(jsonEncode(JSONFormat(text).encode(document).unwrap()));
      for (final source in [
        '[n=1]',
        '[k] > *',
        '[n>2] [k=v1]',
        ':crosses(*)',
      ]) {
        digest.add([
          for (final (_, range) in document.select(
            Selector.parse(source).unwrap(),
          ))
            '$range',
        ]);
      }
      found.add(digest.value);
    }
  }
  return found;
}

/// What a run of [steps] random edits of XML leaves after each tenth.
List<int> layers(int seed, int steps) {
  final random = Random(seed);
  final digest = Digest();
  final found = <int>[];
  final names = _Names();
  var document = Layered.of(
    Text.of('<d>${'<p a="1">some <b>bold</b> text</p><!--c--><q/>' * 8}</d>'),
    const XML(),
    indexed: const ['name'],
  ).unwrap();
  const pieces = ['x', 'ab c', '<b>', '</b>', '<', '>', '<i>y</i>', '"', '&'];
  final note = tagged(0, 0);
  Edit<int> edit() {
    final length = document.items.length;
    final start = random.nextInt(length + 1);
    final stretch = span(start, random.nextInt(min(9, length - start) + 1));
    final items = Text.of(pieces[random.nextInt(pieces.length)]);
    switch (random.nextInt(9)) {
      case 0 || 1 || 2:
        return Edit(1, Insert(start, items));
      case 3:
        return Edit(1, Delete(stretch));
      case 4:
        return Edit(1, Replace(stretch, items));
      case 5:
        return Edit.annotation(
          1,
          Mark<int>(ARange.from(stretch, note.attributes)),
        );
      case 6:
        return Edit(1, Move(stretch, random.nextInt(length + 1)));
      default:
        final layer = 2 + random.nextInt(document.depth - 1);
        final held = document.markers(layer);
        if (held.isEmpty) {
          return Edit(1, Insert(start, items));
        }
        final (marker, range) = held[random.nextInt(held.length)];
        return random.nextBool()
            ? Edit(layer, Unmark<int>(marker))
            : Edit(layer, Update<int>(marker, range.attributes));
    }
  }

  void delta(List<Delta> deltas) {
    for (final delta in deltas) {
      digest
        ..add([for (final marker in delta.created) names(marker)])
        ..add([for (final marker in delta.removed) names(marker)])
        ..add([for (final marker in delta.updated) names(marker)])
        ..add(delta.regions);
    }
  }

  for (var step = 0; step < steps; step++) {
    final result = step % 5 == 4
        ? document.transact([edit(), edit()])
        : document.apply(edit());
    switch (result) {
      case Success(:final value):
        document = value.document;
        delta(value.layers);
        delta(value.annotations);
      case Failure(:final kind, :final message):
        digest.add('$kind ${message.replaceAll(RegExp(r'Marker\(\d+\)'), '')}');
    }
    digest.add(document.items.items.join(','));
    for (var layer = 1; layer <= document.depth; layer++) {
      digest.add([
        for (final (marker, range) in document.markers(layer))
          '${names(marker)}$range${document.extent(layer, marker)}',
      ]);
      digest
        ..add(
          [for (final range in document.diagnostics(layer).items) '$range']
            ..sort(),
        )
        ..add([for (final (_, range) in document.annotations(layer)) '$range']);
      digest.add([
        for (final (_, range) in document.span(layer, span(3, 9))) '$range',
      ]);
    }
    if (step % 10 == 9) {
      found.add(digest.value);
    }
  }
  return found;
}

/// What a run of [steps] random commits and deliveries among three
/// replicas leaves after each tenth.
List<int> replicas(int seed, int steps) {
  final random = Random(seed);
  final digest = Digest();
  final found = <int>[];
  var time = 0;
  final held = [
    for (final id in ['a', 'b', 'c'])
      Replica.create<int>(id, clock: () => ++time).unwrap(),
  ];
  for (var step = 0; step < steps; step++) {
    final at = random.nextInt(3);
    final mine = held[at];
    final length = mine.document.length;
    if (random.nextInt(3) > 0) {
      final start = random.nextInt(length + 1);
      final size = random.nextInt(min(5, length - start) + 1);
      final markers = mine.document.markers;
      final command = switch (random.nextInt(markers.isEmpty ? 4 : 6)) {
        0 || 1 => Insert(start, Text.of('w$step')),
        2 => Delete<int>(span(start, size)),
        3 => Mark<int>(
          tagged(start, size, attributes: {'n': Num(step)}),
          end: _gravities[random.nextInt(2)],
        ),
        4 => Unmark<int>(markers[random.nextInt(markers.length)].$1),
        _ => Update<int>(markers[random.nextInt(markers.length)].$1, {
          'n': Num(-step),
        }),
      };
      held[at] = mine.commit([command]).unwrap().$1;
    } else {
      final from = held[random.nextInt(3)];
      for (final operation in from.since(held[at].heads)) {
        held[at] = held[at].receive(operation).unwrap().$1;
      }
    }
    for (final replica in held) {
      digest
        ..add(replica.document.items.join(','))
        ..add(replica.document.ranges)
        ..add(replica.heads);
    }
    if (step % 10 == 9) {
      found.add(digest.value);
    }
  }
  return found;
}
