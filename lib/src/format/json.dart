part of 'format.dart';

/// Optional bounds on what [JSONFormat] reads and writes, for documents from
/// sources that are not trusted. A `null` bound is unlimited, and so is
/// `const Limits()`, the default.
///
/// Each bound is checked before the allocation it guards, and a value past
/// one is a [Kind.invalid] failure naming the bound and the path.
final class Limits {
  /// Bounds on [items], [payload], [markers], [commands], [attributes],
  /// and [depth].
  const Limits({
    this.items,
    this.payload,
    this.markers,
    this.commands,
    this.attributes,
    this.depth,
  });

  /// Items in any version. Loading checks it before each version is
  /// replayed, so a short history cannot expand past it.
  final int? items;

  /// Items decoded in all: those of the first version and those of every
  /// insert and replace in the history, kept or later deleted. Loading
  /// checks it after each decode, before the next, so it bounds what the
  /// item format is asked to build, to within one decode.
  final int? payload;

  /// Marker ids, in the current version and the history.
  final int? markers;

  /// Commands in the saved history.
  final int? commands;

  /// Attributes on one range or in one update.
  final int? attributes;

  /// Nesting of the lists and maps in the JSON an item format writes.
  final int? depth;
}

/// Whether [count] is past [bound], when there is one. Shared with the
/// replica module; not exported from the package.
bool over(int? bound, int count) => bound != null && count > bound;

/// The failure at [path] for [count] past the bound called [name]. Shared
/// with the replica module; not exported from the package.
Failure<V> exceeds<V>(String path, String name, int count, int? bound) =>
    Failure(Kind.invalid, '$path: $name: $count exceeds $bound');

/// A `Document<T>` as a JSON value, built only from maps, lists, strings,
/// integers, booleans, and `null`.
///
/// The current version's markers get ids in the order of
/// [Document.markers]. With [history], the value holds version 0 and the
/// commands of every later version, and markers that appear only there get
/// the next ids. [decode] and [restore] never throw: input of the wrong
/// shape is a [Kind.syntax] failure and input that cannot be used is
/// [Kind.invalid], each naming its path.
final class JSONFormat<T> implements Format<Document<T>, Object?> {
  /// The format for documents whose items travel through [items].
  const JSONFormat(
    this.items, {
    this.history = false,
    this.limits = const Limits(),
  });

  /// How the document's items travel.
  final Format<Sequence<T>, Object?> items;

  /// Whether [encode] includes every earlier version.
  final bool history;

  /// The bounds [encode], [decode], and [restore] keep to.
  final Limits limits;

  @override
  Result<Object?> encode(Document<T> value) =>
      _save(value, items, history, limits);

  @override
  Result<Document<T>> decode(Object? form) =>
      restore(form).map((restored) => restored.$1);

  /// The document [form] holds, and one fresh [Marker] per saved marker
  /// id, in id order, for callers that keep references to markers across a
  /// save and load.
  Result<(Document<T>, List<Marker>)> restore(Object? form) =>
      _load(form, items, limits);
}

/// [points] as a string that reads back as the same points, or a failure
/// for a value that is not a code point or a surrogate pair that would
/// merge.
Result<String> _string(Iterable<int> points) {
  final list = points.toList(growable: false);
  var high = false;
  for (var position = 0; position < list.length; position++) {
    final point = list[position];
    if (point < 0 || point > 0x10FFFF) {
      return Failure(
        Kind.invalid,
        '$point at position $position is not a code point',
      );
    }
    final low = point >= 0xDC00 && point <= 0xDFFF;
    if (high && low) {
      return Failure(
        Kind.invalid,
        'surrogates at position ${position - 1} would merge into one '
        'character',
      );
    }
    high = point >= 0xD800 && point <= 0xDBFF;
  }
  return Success(String.fromCharCodes(list));
}

/// [document] as a JSON value; see [JSONFormat].
Result<Map<String, Object?>> _save<T>(
  Document<T> document,
  Format<Sequence<T>, Object?> format,
  bool history,
  Limits limits,
) {
  final marks = document.markers;
  // Without a history the only ids are the marks' places, counted below.
  final ids = <Marker, int>{
    if (history)
      for (final (id, (marker, _)) in marks.indexed) marker: id,
  };
  int id(Marker marker) => ids.putIfAbsent(marker, () => ids.length);
  final chain = [document];
  if (history) {
    for (var earlier = document.previous; earlier != null;) {
      chain.add(earlier);
      earlier = earlier.previous;
    }
  }
  final base = chain.last;
  if (over(limits.items, base.length)) {
    return exceeds('format: items', 'items', base.length, limits.items);
  }
  var payload = base.length;
  if (over(limits.payload, payload)) {
    return exceeds('format: items', 'payload', payload, limits.payload);
  }
  final json = <String, Object?>{'libara': 1};
  switch (_written(format, base, 'items', limits.depth)) {
    case Failure(:final kind, :final message):
      return Failure(kind, 'format: $message');
    case Success(:final value):
      json['items'] = value;
  }
  final marked = history ? base.markers : marks;
  if (over(limits.markers, marked.length)) {
    return exceeds('format: markers', 'markers', marked.length, limits.markers);
  }
  final markers = <Object?>[];
  for (final (index, (marker, range)) in marked.indexed) {
    switch (_range(range, base.gravity(marker)!, limits, {
      'id': history ? id(marker) : index,
    })) {
      case Failure(:final kind, :final message):
        return Failure(kind, 'format: markers[$index].$message');
      case Success(:final value):
        markers.add(value);
    }
  }
  json['markers'] = markers;
  if (history) {
    final versions = <Object?>[];
    var total = 0;
    for (final (index, version) in chain.reversed.skip(1).indexed) {
      final path = 'format: history[$index]';
      if (over(limits.items, version.length)) {
        return exceeds(path, 'items', version.length, limits.items);
      }
      total += version.commands.length;
      if (over(limits.commands, total)) {
        return exceeds(path, 'commands', total, limits.commands);
      }
      final commands = <Object?>[];
      for (final (position, command) in version.commands.indexed) {
        payload += switch (command) {
          Insert(:final items) || Replace(:final items) => items.length,
          _ => 0,
        };
        if (over(limits.payload, payload)) {
          return exceeds(
            'format: history[$index][$position]',
            'payload',
            payload,
            limits.payload,
          );
        }
        switch (write(command, id, format, limits)) {
          case Failure(:final kind, :final message):
            return Failure(
              kind,
              'format: history[$index][$position]: $message',
            );
          case Success(:final value):
            commands.add(value);
        }
      }
      versions.add(commands);
    }
    json['history'] = versions;
    if (over(limits.markers, ids.length)) {
      return exceeds('format: history', 'markers', ids.length, limits.markers);
    }
  }
  return Success(json);
}

/// A layered document's annotations as a JSON value, to keep beside the
/// markup [LayeredFormat] gives, which holds no annotations, since no
/// grammar derives or sees them.
///
/// [encode] gives `{"annotations": [...]}`, one entry per annotation, layer
/// by layer and each layer's in start order, each with its `layer`, an
/// `id` counting from 0 in that order, and its `range`, gravities and
/// attributes as [JSONFormat] writes a range's. An annotation over a layer
/// above 1 is saved as the range over that layer's items it is held as:
/// the same markup derives the same units, so the indices find them again.
/// [restore] marks them on a document decoded from the markup. It is not a
/// [Format], since loading needs that document as well as the saved form.
final class AnnotationsFormat {
  /// The format, keeping to [limits].
  const AnnotationsFormat({this.limits = const Limits()});

  /// The bounds [encode] and [restore] keep to.
  final Limits limits;

  /// [document]'s annotations as a JSON value, or the failure, with its
  /// path, for more annotations than `limits.markers`, attributes past
  /// [limits], or text that would not read back.
  Result<Object?> encode<T>(Layered<T> document) {
    var count = 0;
    for (var layer = 1; layer <= document.depth; layer++) {
      count += document.annotations(layer).length;
    }
    if (over(limits.markers, count)) {
      return exceeds('annotations', 'markers', count, limits.markers);
    }
    final entries = <Object?>[];
    for (var layer = 1; layer <= document.depth; layer++) {
      for (final (marker, range) in document.annotations(layer)) {
        final at = 'annotations[${entries.length}]';
        switch (_range(range, document.gravity(layer, marker)!, limits, {
          'layer': layer,
          'id': entries.length,
        })) {
          case Failure(:final kind, :final message):
            return Failure(kind, '$at.$message');
          case Success(:final value):
            entries.add(value);
        }
      }
    }
    return Success({'annotations': entries});
  }

  /// Version 0 of [document], a layered document decoded from the markup
  /// the annotations were saved beside, with every annotation [form] holds
  /// marked, and one fresh [Marker] per saved id, in id order. A form of the
  /// wrong shape, an unknown gravity, a repeated id, a layer outside
  /// `1..depth`, or a range past the end of its layer's items is a
  /// [Kind.syntax] failure naming the entry. A negative range is a
  /// [Kind.invalid] one, and so are more entries than `limits.markers`,
  /// found before any entry is read. Nothing is marked.
  Result<(Layered<T>, List<Marker>)> restore<T>(
    Layered<T> document,
    Object? form,
  ) {
    if (form is! Map<String, Object?> ||
        form['annotations'] is! List<Object?>) {
      return const Failure(
        Kind.syntax,
        'annotations: expected {"annotations": [...]}',
      );
    }
    final entries = form['annotations']! as List<Object?>;
    // Before any entry is read, so a long form costs nothing past the bound.
    if (over(limits.markers, entries.length)) {
      return exceeds('annotations', 'markers', entries.length, limits.markers);
    }
    // The length of each layer, from 1, read once for them all.
    final lengths = [
      document.items.length,
      for (var layer = 2; layer <= document.depth; layer++)
        document.layer(layer).length,
    ];
    final read = <(int, int, ARange, Gravity, Gravity)>[];
    for (final (index, entry) in entries.indexed) {
      final at = 'annotations[$index]';
      switch (_annotation(lengths, entry, at, limits)) {
        case Failure(:final kind, :final message):
          return Failure(kind, message);
        case Success(:final value):
          read.add(value);
      }
    }
    final ids = {for (final (_, id, _, _, _) in read) id};
    if (ids.length != read.length) {
      return const Failure(Kind.syntax, 'annotations: an id is repeated');
    }
    final ordered = ids.toList()..sort();
    final markers = [for (final _ in ordered) Marker()];
    final by = {for (final (index, id) in ordered.indexed) id: markers[index]};
    return document
        .transact([
          for (final (layer, id, range, start, end) in read)
            Edit<T>.annotation(
              layer,
              Mark<Object?>.of(by[id]!, range, start: start, end: end),
            ),
        ])
        .map((change) => (change.document.compact(), markers));
  }
}

/// The annotation [json] holds, for a document whose layers have [lengths],
/// as its layer, id, range, and gravities, or the failure at [path].
Result<(int, int, ARange, Gravity, Gravity)> _annotation(
  List<int> lengths,
  Object? json,
  String path,
  Limits limits,
) {
  if (json is! Map<String, Object?>) {
    return Failure(Kind.syntax, '$path: expected an object');
  }
  final (layer, id) = (json['layer'], json['id']);
  if (layer is! int || layer < 1 || layer > lengths.length) {
    return Failure(Kind.syntax, '$path.layer: expected 1..${lengths.length}');
  }
  if (id is! int) {
    return Failure(Kind.syntax, '$path.id: expected an integer');
  }
  final length = lengths[layer - 1];
  return _span(json['range'], '$path.range').flatMap(
    (span) => span.$1 > length || span.$2 > length - span.$1
        ? Failure(
            Kind.syntax,
            '$path.range: [${span.$1}, ${span.$2}] is outside 0..$length',
          )
        : _gravity(json['start'], '$path.start').flatMap(
            (start) => _gravity(json['end'], '$path.end').flatMap(
              (end) =>
                  _attributes(
                    json['attributes'],
                    '$path.attributes',
                    limits.attributes,
                  ).map(
                    (attributes) => (
                      layer,
                      id,
                      ARange.from(extent(span.$1, span.$2), attributes),
                      start,
                      end,
                    ),
                  ),
            ),
          ),
  );
}

/// [json], a new map saying whose they are, with the range, gravities, and
/// attributes of a marker or a mark command added.
Result<Map<String, Object?>> _range(
  ARange range,
  ({Gravity start, Gravity end}) gravity,
  Limits limits,
  Map<String, Object?> json,
) => _values(range.attributes, limits.attributes).map(
  (attributes) => json
    ..['range'] = [range.start, range.length]
    ..['start'] = gravity.start.name
    ..['end'] = gravity.end.name
    ..['attributes'] = attributes,
);

/// [attributes] as JSON values, or a failure, with the path from
/// `attributes`, for more than [bound] of them or for text that would not
/// read back the same.
Result<Map<String, Object?>> _values(
  Map<String, Value> attributes,
  int? bound,
) {
  if (over(bound, attributes.length)) {
    return exceeds('attributes', 'attributes', attributes.length, bound);
  }
  final json = <String, Object?>{};
  for (final MapEntry(key: name, value: value) in attributes.entries) {
    switch (value) {
      case Str(:final value):
        switch (_string(value.items)) {
          case Failure(:final kind, :final message):
            return Failure(kind, 'attributes.$name: $message');
          case Success(:final value):
            json[name] = value;
        }
      case Num(:final value):
        json[name] = value;
      case Bool(:final value):
        json[name] = value;
      case Nil():
        json[name] = null;
    }
  }
  return Success(json);
}

/// [command] as a JSON value, each marker written as [id] gives it.
///
/// Shared with the replica module, which writes markers as keys; not
/// exported from the package.
Result<Map<String, Object?>> write<T>(
  Command<T> command,
  Object? Function(Marker marker) id,
  Format<Sequence<T>, Object?> format,
  Limits limits,
) => switch (command) {
  Insert(:final position, :final items) => _written(
    format,
    items,
    'items',
    limits.depth,
  ).map((items) => {'command': 'insert', 'position': position, 'items': items}),
  Delete(:final span) => Success({
    'command': 'delete',
    'range': [span.start, span.length],
  }),
  Replace(:final span, :final items) =>
    _written(format, items, 'items', limits.depth).map(
      (items) => {
        'command': 'replace',
        'range': [span.start, span.length],
        'items': items,
      },
    ),
  Mark(:final marker, :final range, :final start, :final end) => _range(
    range,
    (start: start, end: end),
    limits,
    {'command': 'mark', 'id': id(marker)},
  ),
  Unmark(:final marker) => Success({'command': 'unmark', 'id': id(marker)}),
  Move(:final span, :final to, :final crossings) => Success({
    'command': 'move',
    'range': [span.start, span.length],
    'to': to,
    if (crossings.isNotEmpty)
      'crossings': [
        for (final MapEntry(key: marker, value: crossing) in crossings.entries)
          [id(marker), crossing.name],
      ],
  }),
  Update(:final marker, :final attributes) => _values(
    attributes,
    limits.attributes,
  ).map((json) => {'command': 'update', 'id': id(marker), 'attributes': json}),
};

/// The decisions a move's [json] records, each a marker's id read by [ids]
/// and what became of its range: none where [json] is absent.
Result<List<(int, Crossing)>> _crossings(
  Object? json,
  String path,
  Result<int> Function(Object? json, String path) ids,
) {
  if (json == null) {
    return const Success([]);
  }
  if (json is! List<Object?>) {
    return Failure(Kind.syntax, '$path: expected a list');
  }
  final read = <(int, Crossing)>[];
  for (final (index, pair) in json.indexed) {
    final at = '$path[$index]';
    if (pair is! List<Object?> || pair.length != 2) {
      return Failure(Kind.syntax, '$at: expected an id and a crossing');
    }
    final crossing = Crossing.values.where((one) => one.name == pair[1]);
    if (crossing.isEmpty) {
      return Failure(Kind.syntax, '$at: unknown crossing');
    }
    switch (ids(pair[0], at)) {
      case Failure(:final kind, :final message):
        return Failure(kind, message);
      case Success(:final value):
        read.add((value, crossing.first));
    }
  }
  return Success(read);
}

/// A command built once every marker exists, from the markers by id.
typedef _Build<T> = Command<T> Function(List<Marker> markers);

/// A marker id and the path where it appeared.
typedef _Id = (int, String);

/// Reads a marker id from JSON at a path.
typedef _Ids = Result<int> Function(Object? json, String path);

/// A marker id written as an integer, as documents save them.
Result<int> _integer(Object? json, String path) => switch (json) {
  final int id => Success(id),
  _ => Failure(Kind.syntax, '$path: expected an integer'),
};

/// A saved command: the marker ids it refers to, how to build it, and the
/// most items it removes and the items it adds, so replay can be bounded
/// before it runs.
typedef _Read<T> = (List<_Id>, _Build<T>, int, int);

/// The document [json] holds, and its markers in id order; see
/// [JSONFormat.restore].
Result<(Document<T>, List<Marker>)> _load<T>(
  Object? json,
  Format<Sequence<T>, Object?> format,
  Limits limits,
) {
  if (json is! Map<String, Object?>) {
    return const Failure(Kind.syntax, 'format: expected an object');
  }
  final version = json['libara'];
  if (version is! int) {
    return const Failure(Kind.syntax, 'format: libara: expected a version');
  }
  if (version != 1) {
    return Failure(Kind.invalid, 'format: unsupported version $version');
  }
  return _decoded(format, json['items'], 'format: items').flatMap((items) {
    if (over(limits.items, items.length)) {
      return exceeds('format: items', 'items', items.length, limits.items);
    }
    var payload = items.length;
    if (over(limits.payload, payload)) {
      return exceeds('format: items', 'payload', payload, limits.payload);
    }
    final ids = <_Id>[];
    final marks = <Mark<T> Function(List<Marker> markers)>[];
    final entries = json['markers'];
    if (entries is! List<Object?>) {
      return const Failure(Kind.syntax, 'format: markers: expected a list');
    }
    if (over(limits.markers, entries.length)) {
      return exceeds(
        'format: markers',
        'markers',
        entries.length,
        limits.markers,
      );
    }
    final seen = <int>{};
    for (final (index, entry) in entries.indexed) {
      // Read without its path, which only a failure needs.
      switch (_mark<T>(entry, items.length, limits.attributes, _integer)) {
        case Failure(:final kind, :final message):
          return Failure(kind, 'format: markers[$index]$message');
        case Success(value: (final id, final build)):
          if (!seen.add(id)) {
            return Failure(
              Kind.invalid,
              'format: markers[$index].id: repeated id $id',
            );
          }
          marks.add(build);
      }
    }
    final steps = <List<_Read<T>>>[];
    final saved = json['history'];
    if (saved != null) {
      if (saved is! List<Object?>) {
        return const Failure(Kind.syntax, 'format: history: expected a list');
      }
      var total = 0;
      for (final (index, commands) in saved.indexed) {
        if (commands is! List<Object?> || commands.isEmpty) {
          return Failure(
            Kind.syntax,
            'format: history[$index]: expected a non-empty list',
          );
        }
        total += commands.length;
        if (over(limits.commands, total)) {
          return exceeds(
            'format: history[$index]',
            'commands',
            total,
            limits.commands,
          );
        }
        final step = <_Read<T>>[];
        for (final (position, command) in commands.indexed) {
          switch (read(
            command,
            'history[$index][$position]',
            format,
            limits.attributes,
            _integer,
          )) {
            case Failure(:final kind, :final message):
              return Failure(kind, 'format: $message');
            case Success(:final value):
              payload += value.$4;
              if (over(limits.payload, payload)) {
                return exceeds(
                  'format: history[$index][$position]',
                  'payload',
                  payload,
                  limits.payload,
                );
              }
              ids.addAll(value.$1);
              step.add(value);
          }
        }
        steps.add(step);
      }
    }
    // Those of the marks, in their order, then those of the history.
    final held = seen.toList();
    seen.addAll([for (final (id, _) in ids) id]);
    final count = seen.length;
    if (over(limits.markers, count)) {
      return exceeds('format: history', 'markers', count, limits.markers);
    }
    for (final (index, id) in held.indexed) {
      if (id < 0 || id >= count) {
        return Failure(
          Kind.invalid,
          'format: markers[$index].id: unknown id $id',
        );
      }
    }
    for (final (id, path) in ids) {
      if (id < 0 || id >= count) {
        return Failure(Kind.invalid, 'format: $path: unknown id $id');
      }
    }
    final markers = List.generate(count, (_) => Marker());
    Document<T> document;
    switch (placed(Document.of(items), [
      for (final build in marks) build(markers),
    ])) {
      case Failure(:final kind, :final message):
        return Failure(kind, 'format: markers: $message');
      case Success(:final value):
        document = value;
    }
    var length = items.length;
    for (final (index, step) in steps.indexed) {
      // Bounded before the version is built: a deletion removes at most
      // its span, and replay fails anyway when it removes less.
      for (final (position, (_, _, removed, added)) in step.indexed) {
        length = max(0, length - removed) + added;
        if (over(limits.items, length)) {
          return exceeds(
            'format: history[$index][$position]',
            'items',
            length,
            limits.items,
          );
        }
      }
      switch (document.transact([
        for (final (_, build, _, _) in step) build(markers),
      ])) {
        case Failure(:final kind, :final message):
          return Failure(kind, 'format: history[$index]: $message');
        case Success(:final value):
          document = value;
      }
    }
    return Success((document, List<Marker>.unmodifiable(markers)));
  });
}

/// The id of the marker [json] describes, read by [ids], and how to build
/// its mark. With [length], the range must fit that many items. [bound]
/// limits its attributes. A failure's message starts with the path from
/// [json], so that no path is made for a marker that reads.
Result<(int, Mark<T> Function(List<Marker> markers))> _mark<T>(
  Object? json,
  int? length,
  int? bound,
  _Ids ids,
) {
  if (json is! Map<String, Object?>) {
    return const Failure(Kind.syntax, ': expected an object');
  }
  return ids(json['id'], '.id').flatMap(
    (id) => _span(json['range'], '.range').flatMap((span) {
      final (start, size) = span;
      if (length != null && (start > length || size > length - start)) {
        return Failure(
          Kind.invalid,
          '.range: [$start, $size] does not fit $length items',
        );
      }
      return _gravity(json['start'], '.start').flatMap(
        (first) => _gravity(json['end'], '.end').flatMap(
          (last) =>
              _attributes(json['attributes'], '.attributes', bound).flatMap(
                (attributes) =>
                    _prefix(
                      ARange.create(start, size, attributes: attributes),
                      '.range',
                    ).map(
                      (range) => (
                        id,
                        (markers) => Mark<T>.of(
                          markers[id],
                          range,
                          start: first,
                          end: last,
                        ),
                      ),
                    ),
              ),
        ),
      );
    }),
  );
}

/// The command [json] describes, with at most [bound] attributes and its
/// markers' ids read by [ids]: the ids with their paths, how to build the
/// command from the markers by id, and the most items it removes and the
/// items it adds.
///
/// Shared with the replica module, which reads markers from keys; not
/// exported from the package.
Result<
  (List<(int, String)>, Command<T> Function(List<Marker> markers), int, int)
>
read<T>(
  Object? json,
  String path,
  Format<Sequence<T>, Object?> format,
  int? bound,
  Result<int> Function(Object? json, String path) ids,
) {
  if (json is! Map<String, Object?>) {
    return Failure(Kind.syntax, '$path: expected an object');
  }
  Result<int> id() => ids(json['id'], '$path.id');
  Result<Sequence<T>> items() => _decoded(format, json['items'], '$path.items');
  Result<Range> range() => _span(
    json['range'],
    '$path.range',
  ).flatMap((span) => _prefix(Range.create(span.$1, span.$2), '$path.range'));
  return switch (json['command']) {
    'insert' => switch (json['position']) {
      final int position => items().map(
        (items) => (<_Id>[], (_) => Insert(position, items), 0, items.length),
      ),
      _ => Failure(Kind.syntax, '$path.position: expected an integer'),
    },
    'delete' => range().map(
      (span) => (<_Id>[], (_) => Delete<T>(span), span.length, 0),
    ),
    'replace' => range().flatMap(
      (span) => items().map(
        (items) =>
            (<_Id>[], (_) => Replace(span, items), span.length, items.length),
      ),
    ),
    'move' => switch (json['to']) {
      final int to => range().flatMap(
        (span) => _crossings(json['crossings'], '$path.crossings', ids).map(
          (crossings) => (
            [for (final (id, _) in crossings) (id, '$path.crossings')],
            (markers) => Move<T>(span, to, {
              for (final (id, crossing) in crossings) markers[id]: crossing,
            }),
            0,
            0,
          ),
        ),
      ),
      _ => Failure(Kind.syntax, '$path.to: expected an integer'),
    },
    'mark' => switch (_mark<T>(json, null, bound, ids)) {
      Failure(:final kind, :final message) => Failure(kind, '$path$message'),
      Success(value: (final id, final build)) => Success((
        [(id, '$path.id')],
        build,
        0,
        0,
      )),
    },
    'unmark' => id().map(
      (id) => ([(id, '$path.id')], (markers) => Unmark<T>(markers[id]), 0, 0),
    ),
    'update' => id().flatMap(
      (id) => _attributes(json['attributes'], '$path.attributes', bound).map(
        (attributes) => (
          [(id, '$path.id')],
          (markers) => Update<T>(markers[id], attributes),
          0,
          0,
        ),
      ),
    ),
    _ => Failure(Kind.syntax, '$path.command: unknown command'),
  };
}

/// The `[start, length]` pair [json] holds, both non-negative.
Result<(int, int)> _span(Object? json, String path) {
  if (json is! List<Object?> ||
      json.length != 2 ||
      json[0] is! int ||
      json[1] is! int) {
    return Failure(Kind.syntax, '$path: expected [start, length]');
  }
  final (start, length) = (json[0]! as int, json[1]! as int);
  if (start < 0 || length < 0) {
    return Failure(Kind.invalid, '$path: [$start, $length] is negative');
  }
  return Success((start, length));
}

Result<Gravity> _gravity(Object? json, String path) => switch (json) {
  'left' => const Success(Gravity.left),
  'right' => const Success(Gravity.right),
  _ => Failure(Kind.syntax, '$path: expected "left" or "right"'),
};

Result<Map<String, Value>> _attributes(Object? json, String path, int? bound) {
  if (json is! Map<String, Object?>) {
    return Failure(Kind.syntax, '$path: expected an object');
  }
  if (over(bound, json.length)) {
    return exceeds(path, 'attributes', json.length, bound);
  }
  final attributes = <String, Value>{};
  for (final MapEntry(key: name, value: value) in json.entries) {
    final Value? decoded = switch (value) {
      final String text => Str(Text.of(text)),
      // In JavaScript an infinite number is an integer too.
      final int number when number.isFinite => Num(number),
      final bool flag => Bool(flag),
      null => const Nil(),
      _ => null,
    };
    if (decoded == null) {
      return Failure(
        Kind.syntax,
        '$path.$name: expected a string, integer, boolean, or null',
      );
    }
    attributes[name] = decoded;
  }
  return Success(attributes);
}

/// [items] written by [format], or a [Kind.invalid] failure naming [path]
/// when the format throws or writes something that is not JSON, or JSON
/// nested deeper than [depth].
///
/// The format is the caller's code, so this is where the library turns its
/// exceptions into failures; the only other place the library catches is
/// the layered document's calls into a grammar.
Result<Object?> _written<T>(
  Format<Sequence<T>, Object?> format,
  Sequence<T> items,
  String path,
  int? depth,
) {
  final Result<Object?> result;
  try {
    result = format.encode(items);
  } on Object catch (error) {
    return Failure(Kind.invalid, '$path: format threw $error');
  }
  return _prefix(
    result,
    path,
  ).flatMap((json) => _json(json, path, depth).map((_) => json));
}

/// The items [format] reads from [json], or a [Kind.invalid] failure naming
/// [path] when the format throws.
Result<Sequence<T>> _decoded<T>(
  Format<Sequence<T>, Object?> format,
  Object? json,
  String path,
) {
  try {
    return _prefix(format.decode(json), path);
  } on Object catch (error) {
    return Failure(Kind.invalid, '$path: format threw $error');
  }
}

/// Nothing, or a [Kind.invalid] failure for the first part of [value] that
/// `jsonEncode` would reject: anything but `null`, a boolean, an integer, a
/// finite double, a string, a list, or a map with string keys, or a list or
/// map that contains itself, or lists and maps nested deeper than [bound].
/// [path] names [value] in failures.
///
/// The walk keeps its own stack, so nesting of any depth costs heap rather
/// than the Dart stack, and visits in the order a recursive walk would, so
/// the first failure is the same. Whole paths are built only for a failure.
Result<void> _json(Object? value, String path, int? bound) {
  // The lists and maps around the part being checked.
  final open = Set<Object>.identity();
  final pending = <(Object?, _Place?, _Visit)>[(value, null, _Visit.check)];
  String at(_Place? place) => place?.path(path) ?? path;
  while (pending.isNotEmpty) {
    final (part, place, visit) = pending.removeLast();
    switch (visit) {
      case _Visit.leave:
        open.remove(part);
        continue;
      case _Visit.entry:
        final MapEntry(:key, value: item) = part as MapEntry<Object?, Object?>;
        if (key is! String) {
          return Failure(
            Kind.invalid,
            '${at(place)}: key $key is not a string',
          );
        }
        pending.add((item, _Place(place, '.$key'), _Visit.check));
        continue;
      case _Visit.check:
    }
    switch (part) {
      case null || bool() || int() || String():
        break;
      case final double number:
        if (!number.isFinite) {
          return Failure(
            Kind.invalid,
            '${at(place)}: $number is not a finite number',
          );
        }
      case final List<Object?> list:
        if (!open.add(list)) {
          return Failure(
            Kind.invalid,
            '${at(place)}: the list contains itself',
          );
        }
        if (over(bound, _Place.depth(place) + 1)) {
          return exceeds(at(place), 'depth', _Place.depth(place) + 1, bound);
        }
        pending.add((list, place, _Visit.leave));
        for (var index = list.length - 1; index >= 0; index--) {
          pending.add((list[index], _Place(place, '[$index]'), _Visit.check));
        }
      case final Map<Object?, Object?> map:
        if (!open.add(map)) {
          return Failure(Kind.invalid, '${at(place)}: the map contains itself');
        }
        if (over(bound, _Place.depth(place) + 1)) {
          return exceeds(at(place), 'depth', _Place.depth(place) + 1, bound);
        }
        pending.add((map, place, _Visit.leave));
        for (final entry in map.entries.toList().reversed) {
          pending.add((entry, place, _Visit.entry));
        }
      default:
        return Failure(
          Kind.invalid,
          '${at(place)}: ${part.runtimeType} is not a JSON value',
        );
    }
  }
  return const Success(null);
}

/// What [_json] does with a part it takes from its stack.
enum _Visit {
  /// Check the part, and stack what it contains.
  check,

  /// Check a map entry's key, and stack its value.
  entry,

  /// Leave a list or map whose contents are all checked.
  leave,
}

/// Where a part sits in the JSON [_json] walks: the [step] into it from the
/// container at [up], or from the top when [up] is `null`.
final class _Place {
  _Place(this.up, this.step) : steps = depth(up) + 1;

  final _Place? up;

  /// `[index]` or `.key`.
  final String step;

  /// The steps from the top to here.
  final int steps;

  /// The steps from the top to [place], 0 at the top.
  static int depth(_Place? place) => place?.steps ?? 0;

  /// The path to this place from [root].
  String path(String root) {
    final steps = <String>[];
    for (_Place? place = this; place != null; place = place.up) {
      steps.add(place.step);
    }
    return root + steps.reversed.join();
  }
}

/// [result] with a failure's message prefixed by `[path]: `.
Result<V> _prefix<V>(Result<V> result, String path) => switch (result) {
  Success() => result,
  Failure(:final kind, :final message) => Failure(kind, '$path: $message'),
};
