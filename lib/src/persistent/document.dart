import 'dart:collection';
import 'dart:math';

import '../attributed/attributed.dart';
import '../range/order.dart';
import '../range/range.dart';
import '../sequence/sequence.dart';
import 'carry.dart';
import 'command.dart';
import 'endpoints.dart';
import 'index.dart';
import 'label.dart';
import 'content.dart';

/// What a document records for each marker: the labels and gravities of its
/// two endpoints, and the attributes of its range.
///
/// A class rather than a record, since a list of records checks each one's
/// fields as it is stored.
final class _Entry {
  const _Entry(this.first, this.last, this.start, this.end, this.attributes);

  final Label first;
  final Label last;
  final Gravity start;
  final Gravity end;
  final Map<String, Value> attributes;
}

/// Ranges apart from their positions, each at one place in every list: its
/// marker, its gravities, and its attributes.
typedef _Held = ({
  List<Marker> markers,
  List<Gravity> starts,
  List<Gravity> ends,
  List<Map<String, Value>> attributes,
});

/// For each attribute key a document indexes, the markers whose ranges
/// say it. A key it does not index has no entry.
typedef _Keys = Map<String, Index<bool>>;

/// The structures that make up one version: the items, one endpoint tree
/// per gravity, the marker index, and the markers by attribute key.
typedef _Parts<T> = ({
  Content<T> content,
  Endpoints<Marker> right,
  Endpoints<Marker> left,
  Index<_Entry> index,
  _Keys keys,
});

/// [keys] with [marker] taken out under each of [taken] and put in under
/// each of [put] that [keys] indexes: a copy, sharing every key's markers
/// it leaves alone.
_Keys _rekeyed(
  _Keys keys,
  Marker marker,
  Iterable<String> taken,
  Iterable<String> put,
) {
  final out = [
    for (final key in taken)
      if (keys.containsKey(key)) key,
  ];
  final into = [
    for (final key in put)
      if (keys.containsKey(key)) key,
  ];
  if (out.isEmpty && into.isEmpty) {
    return keys;
  }
  final next = {...keys};
  for (final key in out) {
    next[key] = next[key]!.remove(marker);
  }
  for (final key in into) {
    next[key] = next[key]!.put(marker, true);
  }
  return Map.unmodifiable(next);
}

/// No markers yet under each of [indexed].
_Keys _unkeyed(Iterable<String> indexed) => Map.unmodifiable({
  for (final key in indexed) key: const Index<bool>.empty(),
});

/// A persistent, versioned sequence whose ranges move with its items.
///
/// Every edit is a [Command] passed to [apply], which returns a new version
/// linked to this one through [previous]. Earlier versions stay valid and
/// unchanged, so undo is a step back through [previous].
final class Document<T> with SequenceBase<T> {
  Document._(_Parts<T> parts, this.version, this.previous, this._log)
    : _content = parts.content,
      _right = parts.right,
      _left = parts.left,
      _index = parts.index,
      _keys = parts.keys;

  /// Version 0 of a document holding [items], whose ranges saying one of
  /// [indexed] [having] finds by key, as every later version does.
  Document.of(Sequence<T> items, {Iterable<String> indexed = const []})
    : this._(
        (
          content: Content.of(items.items),
          right: const Endpoints.empty(),
          left: const Endpoints.empty(),
          index: const Index.empty(),
          keys: _unkeyed(indexed),
        ),
        0,
        null,
        null,
      );

  /// Version 0 of a document with no items.
  Document.empty()
    : this._(
        (
          content: Content<T>.empty(),
          right: const Endpoints.empty(),
          left: const Endpoints.empty(),
          index: const Index.empty(),
          keys: const {},
        ),
        0,
        null,
        null,
      );

  final Content<T> _content;

  /// Endpoints with right gravity, which move past items inserted at them.
  final Endpoints<Marker> _right;

  /// Endpoints with left gravity, which stay before items inserted at them.
  final Endpoints<Marker> _left;

  final Index<_Entry> _index;

  final _Keys _keys;

  _Parts<T> get _parts => (
    content: _content,
    right: _right,
    left: _left,
    index: _index,
    keys: _keys,
  );

  Endpoints<Marker> _tree(Gravity gravity) =>
      gravity == Gravity.right ? _right : _left;

  /// 0 for a created document, else one more than [previous]'s.
  final int version;

  /// The version this one was derived from, or `null` for version 0.
  final Document<T>? previous;

  /// The commands that turned [previous] into this version, latest first,
  /// shared with the version they were coalesced into.
  final _Log<T>? _log;

  /// The commands that turned [previous] into this version, in order.
  ///
  /// Built when read, in time proportional to their number.
  List<Command<T>> get commands {
    final last = _log;
    if (last != null && last.before == null) {
      return UnmodifiableListView(last.run);
    }
    final runs = <List<Command<T>>>[];
    for (var log = _log; log != null; log = log.before) {
      runs.add(log.run);
    }
    return List.unmodifiable([for (final run in runs.reversed) ...run]);
  }

  /// This document with [command] applied.
  ///
  /// The result is the next version, whose [previous] is this document. With
  /// [flatten] it instead replaces this version: it keeps this [version] and
  /// [previous] and appends [command] to [commands], so one step back
  /// undoes every coalesced command. A command that does not fit the
  /// document is a failure, and this document is unchanged.
  ///
  /// [crossing] decides, for a [Move], each range that has one end inside
  /// the items moved and one outside them; by default the move fails.
  Result<Document<T>> apply(
    Command<T> command, {
    bool flatten = false,
    Crossing Function(ARange range) crossing = _refused,
  }) {
    // A move is logged with what it decided of the ranges crossing it.
    var logged = command;
    final Result<_Parts<T>> edited = switch (command) {
      Insert(:final position, :final items) =>
        _content
            .insertAll(position, items.items)
            .map(
              (content) => _carried(content, position, position, items.length),
            ),
      Delete(:final span) =>
        _content
            .deleteAll(span)
            .map((content) => _carried(content, span.start, span.end, 0)),
      // A deletion then an insertion at the span's start.
      Replace(:final span, :final items) => switch (outside(span, length)) {
        final position? => Failure.bounds('replace', position),
        null =>
          _content
              .deleteAll(span)
              .flatMap((content) => content.insertAll(span.start, items.items))
              .map(
                (content) =>
                    _carried(content, span.start, span.end, items.length),
              ),
      },
      Mark(:final range, :final start, :final end, :final marker) => _mark(
        range,
        start,
        end,
        marker,
      ),
      Unmark(:final marker) => _unmark(marker),
      Update(:final marker, :final attributes) => _update(marker, attributes),
      Move() => _move(command, crossing).map((done) {
        logged = done.$2;
        return done.$1;
      }),
    };
    return edited.map(
      (parts) => flatten
          ? Document._(parts, version, previous, _Log([logged], _log))
          : Document._(parts, version + 1, this, _Log([logged], null)),
    );
  }

  /// The parts once the items from [start] to [end] have given way to
  /// [count] others, making [content].
  ///
  /// Endpoints inside collapse to [start]. One exactly there then moves past
  /// the new items with right gravity and stays before them with left, so
  /// an endpoint at [end] stays only in the left tree.
  _Parts<T> _carried(Content<T> content, int start, int end, int count) => (
    content: content,
    right: _right.carry(start, end, start + count, start + count - end),
    left: _left.carry(start + 1, end + 1, start, start + count - end),
    index: _index,
    keys: _keys,
  );

  /// [position] in [from], this version or an earlier one in its history,
  /// carried through the commands between them into this version's
  /// positions, as an endpoint with [gravity] there would be.
  ///
  /// Gravity decides an insertion exactly at the position: right moves
  /// past the inserted items, left stays before them. A deletion holding
  /// the position moves it to the deletion's start. A [Kind.invalid]
  /// failure when [from] is not in the history, which includes a version
  /// before a [compact], or [position] is outside `0..from.length`. Costs
  /// O(q) for the q commands between them.
  Result<int> map(Document<T> from, int position, Gravity gravity) {
    if (position < 0 || position > from.length) {
      return Failure(
        Kind.invalid,
        'map: $position is outside 0..${from.length}',
      );
    }
    final versions = <Document<T>>[];
    Document<T>? version = this;
    while (version != null && !identical(version, from)) {
      versions.add(version);
      version = version.previous;
    }
    if (version == null) {
      return Failure(
        Kind.invalid,
        'map: version ${from.version} is not in the history of this one',
      );
    }
    var at = position;
    for (final version in versions.reversed) {
      for (final command in version.commands) {
        at = _moved(at, gravity, command);
      }
    }
    return Success(at);
  }

  /// [position] after [command], as an endpoint with [gravity] moves:
  /// collapsed by a deletion holding it, then shifted by items inserted
  /// after it, or at it with right gravity.
  static int _moved(int position, Gravity gravity, Command<Object?> command) {
    if (command is Move<Object?>) {
      return moved(position, gravity, command);
    }
    final (at, cut, put) = switch (command) {
      Insert(:final position, :final items) => (position, 0, items.length),
      Delete(:final span) => (span.start, span.length, 0),
      Replace(:final span, :final items) => (
        span.start,
        span.length,
        items.length,
      ),
      // A move is carried above.
      Mark() || Unmark() || Update() || Move() => (0, 0, 0),
    };
    final kept = position <= at
        ? position
        : position < at + cut
        ? at
        : position - cut;
    final shifted = gravity == Gravity.right ? kept >= at : kept > at;
    return put > 0 && shifted ? kept + put : kept;
  }

  /// This document with every one of [commands] applied in order, each to
  /// the result of the one before, as one new version.
  ///
  /// The result's [previous] is this document and its [commands] are
  /// [commands], so one step back undoes them all. An empty list returns
  /// this document. The first command that fails makes the whole
  /// transaction fail: its failure is returned with its kind and a message
  /// naming the command, and this document is unchanged.
  ///
  /// [crossing] decides for every [Move] among them, as for [apply].
  Result<Document<T>> transact(
    List<Command<T>> commands, {
    Crossing Function(ARange range) crossing = _refused,
  }) {
    if (commands.isEmpty) {
      return Success(this);
    }
    var current = this;
    // With no ranges yet, a leading run of marks is placed in one pass.
    final marks = _index.length == 0
        ? [
            for (final command in commands.takeWhile((c) => c is Mark<T>))
              command as Mark<T>,
          ]
        : <Mark<T>>[];
    if (marks.length > 1) {
      if (_unfit(marks) case (final index, final kind, final message)?) {
        return Failure(kind, 'transact: command $index: mark: $message');
      }
      current = Document._(_markAll(marks), version, previous, null);
    }
    final log = List.of(commands, growable: false);
    for (
      var index = marks.length > 1 ? marks.length : 0;
      index < log.length;
      index++
    ) {
      switch (current.apply(log[index], crossing: crossing)) {
        case Success(:final value):
          current = value;
          // As apply logged it, so a move keeps what it decided.
          log[index] = value._log!.run.last;
        case Failure(:final kind, :final message):
          return Failure(kind, 'transact: command $index: $message');
      }
    }
    return Success(
      Document._(current._parts, version + 1, this, _Log(log, null)),
    );
  }

  /// The index of the first of [marks] that does not fit this document,
  /// which has no ranges, or whose marker one before it has, with the
  /// failure's kind and message; or `null` when all can be placed.
  (int, Kind, String)? _unfit(List<Mark<T>> marks) {
    // Markers in the order they were made are distinct.
    final seen = ascending([for (final mark in marks) mark.marker])
        ? null
        : <int>{};
    for (final (index, mark) in marks.indexed) {
      if (outside(mark.range, length) case final position?) {
        return (index, Kind.bounds, 'position $position is out of bounds');
      }
      if (seen != null && !seen.add(mark.marker.sequence)) {
        return (index, Kind.invalid, '${mark.marker} is already present');
      }
    }
    return null;
  }

  /// The parts with every one of [marks] placed, for a document with no
  /// ranges: each tree's endpoints sorted as marking them one by one would
  /// order them, then labelled evenly and built in one pass.
  _Parts<T> _markAll(List<Mark<T>> marks) {
    // Each endpoint goes after those already at its position, so ties keep
    // the order of the marks, and a range's start comes before its end: so
    // each is ordered by its position, its mark, and whether it ends, which
    // one integer holds, and integers sort without a comparison to call.
    final count = marks.length;
    int key(int position, int index, bool start) =>
        (position * count + index) * 2 + (start ? 0 : 1);
    ({List<int> positions, List<int> ends}) placed(Gravity gravity) {
      final all = List.filled(count * 2, 0);
      var size = 0;
      var sorted = true;
      void add(int key) {
        // Marks come in start order, so the keys are often in order
        // already, and a look costs less than a sort.
        sorted = sorted && (size == 0 || all[size - 1] < key);
        all[size++] = key;
      }

      for (var index = 0; index < count; index++) {
        final mark = marks[index];
        if (mark.start == gravity) {
          add(key(mark.range.start, index, true));
        }
        if (mark.end == gravity) {
          add(key(mark.range.end, index, false));
        }
      }
      final keys = size == all.length ? all : all.sublist(0, size);
      if (!sorted) {
        keys.sort((a, b) => a - b);
      }
      final positions = List.filled(keys.length, 0);
      for (var at = 0; at < keys.length; at++) {
        final key = keys[at];
        final position = key ~/ (count * 2);
        positions[at] = position;
        keys[at] = key - position * count * 2;
      }
      return (positions: positions, ends: keys);
    }

    return _laid(
      _content,
      (
        markers: [for (final mark in marks) mark.marker],
        starts: [for (final mark in marks) mark.start],
        ends: [for (final mark in marks) mark.end],
        attributes: [for (final mark in marks) mark.range.attributes],
      ),
      placed(Gravity.right),
      placed(Gravity.left),
      _grouped(marks, _keys.keys),
    );
  }

  /// The parts holding [content] and [held], whose endpoints are, in each
  /// tree's order, at `positions`: each of `ends` names one by twice its
  /// range's place in [held], and one more for its end. Labelled evenly and
  /// built in one pass.
  static _Parts<T> _laid<T>(
    Content<T> content,
    _Held held,
    ({List<int> positions, List<int> ends}) right,
    ({List<int> positions, List<int> ends}) left,
    _Keys keys,
  ) {
    final (:markers, :starts, :ends, :attributes) = held;
    // The label of each endpoint, by what names it.
    final labels = List<Label?>.filled(markers.length * 2, null);
    for (final (positions: _, ends: placed) in [right, left]) {
      final spread = Label.spread(placed.length);
      for (var at = 0; at < placed.length; at++) {
        labels[placed[at]] = spread[at];
      }
    }
    Endpoints<Marker> build(({List<int> positions, List<int> ends}) placed) =>
        Endpoints.built(
          placed.positions,
          List.generate(placed.ends.length, (at) {
            final end = placed.ends[at];
            return Point(
              labels[end]!,
              markers[end ~/ 2],
              start: end.isEven,
              partner: end.isEven ? labels[end + 1] : null,
              elsewhere: starts[end ~/ 2] != ends[end ~/ 2],
            );
          }, growable: false),
        );
    return (
      content: content,
      right: build(right),
      left: build(left),
      keys: keys,
      index: Index.of(markers, [
        for (var at = 0; at < markers.length; at++)
          _Entry(
            labels[at * 2]!,
            labels[at * 2 + 1]!,
            starts[at],
            ends[at],
            attributes[at],
          ),
      ]),
    );
  }

  /// The markers of [marks] under each of [indexed] their ranges say.
  static _Keys _grouped<T>(List<Mark<T>> marks, Iterable<String> indexed) =>
      Map.unmodifiable({
        for (final key in indexed)
          key: switch ([
            for (final mark in marks)
              if (mark.range.attributes.containsKey(key)) mark.marker,
          ]) {
            final held => Index.of(held, List.filled(held.length, true)),
          },
      });

  Result<_Parts<T>> _mark(
    ARange range,
    Gravity start,
    Gravity end,
    Marker marker,
  ) {
    if (outside(range, length) case final position?) {
      return Failure.bounds('mark', position);
    }
    if (_index.taken(marker)) {
      return Failure(Kind.invalid, 'mark: $marker is already present');
    }
    final Result<(_Parts<T>, Label, Label)> placed;
    if (start == end) {
      placed = _tree(start).add(marker, range.start, range.end).map((added) {
        final (tree, low, high) = added;
        return (_with(_parts, start, tree), low, high);
      });
    } else {
      // The end goes first, so the start can record its label.
      placed = _tree(end).put(marker, range.end, false).flatMap((closed) {
        final (closing, high) = closed;
        return _tree(start)
            .put(marker, range.start, true, partner: high)
            .map((opened) {
              final (opening, low) = opened;
              return (
                _with(_with(_parts, start, opening), end, closing),
                low,
                high,
              );
            });
      });
    }
    return placed.map((placement) {
      final (parts, first, last) = placement;
      final entry = _Entry(first, last, start, end, range.attributes);
      return (
        content: parts.content,
        right: parts.right,
        left: parts.left,
        index: _index.put(marker, entry),
        keys: _rekeyed(_keys, marker, const [], range.attributes.keys),
      );
    });
  }

  /// The parts with the items of [move] moved, every range carried with
  /// them or past them, and each one crossing an edge of its span decided
  /// by the move, or else by [crossing]; and the move with every decision
  /// it made.
  ///
  /// Every endpoint is placed again in one pass, as [transact] places a
  /// leading run of marks, so the labels come out evenly spaced.
  Result<(_Parts<T>, Move<T>)> _move(
    Move<T> move,
    Crossing Function(ARange range) crossing,
  ) {
    final Move(:span, :to) = move;
    if (outside(span, length) case final position?) {
      return Failure.bounds('move', position);
    }
    if (to < 0 || to > length) {
      return Failure.bounds('move', to);
    }
    final (start, end) = (span.start, span.end);
    if (start < to && to < end) {
      return Failure(Kind.invalid, 'move: $to is inside $span');
    }
    if (to == start || to == end) {
      return Success((_parts, Move(span, to)));
    }
    final decided = <Marker, Crossing>{};
    final moved = _content.slice(start, span.length);
    final marks = <Mark<T>>[];
    for (final (marker, range) in markers) {
      final entry = _index.get(marker)!;
      var (first, last) = (range.start, range.end);
      // Whether its start, and its end, go with the items.
      var (leads, trails) = (false, false);
      final within =
          start <= first &&
          last <= end &&
          (first < last || (start < first && first < end));
      if (within) {
        (leads, trails) = (true, true);
      } else if (first < end &&
          start < last &&
          !(first < start && end < last)) {
        // Crossing: overlapping the items, holding only some of them. A
        // range sharing one edge with them and running past the other
        // holds some of them and not all.
        final decision = move.crossings[marker] ?? crossing(range);
        decided[marker] = decision;
        // Whether it is its end that lies among the items, or its start.
        final trailing = first < start;
        switch (decision) {
          case Crossing.refuse:
            return Failure(Kind.invalid, 'move: $range crosses $span');
          case Crossing.clamp:
            if (trailing) {
              last = start;
            } else {
              first = end;
            }
          case Crossing.follow:
            if (trailing) {
              trails = true;
            } else {
              leads = true;
            }
        }
      }
      final placed = carried(first, entry.start, span, to, inside: leads);
      final ended = carried(last, entry.end, span, to, inside: trails);
      // Following the items can turn a range inside out, which fails. An
      // empty range whose start goes past items arriving where it stands,
      // and whose end stays, is left as a deletion and an insertion leave
      // it: empty, at its start.
      if (ended < placed && decided[marker] == Crossing.follow) {
        return Failure(Kind.invalid, 'move: $range would end before it starts');
      }
      marks.add(
        Mark.of(
          marker,
          sharing(
            placed,
            ended < placed ? 0 : ended - placed,
            entry.attributes,
          ),
          start: entry.start,
          end: entry.end,
        ),
      );
    }
    final at = to < start ? to : to - span.length;
    return _content
        .deleteAll(span)
        .flatMap((content) => content.insertAll(at, moved))
        .map(
          (content) => (
            Document<T>._(
              (
                content: content,
                right: const Endpoints.empty(),
                left: const Endpoints.empty(),
                index: const Index.empty(),
                keys: _unkeyed(_keys.keys),
              ),
              version,
              previous,
              null,
            )._markAll(marks),
            Move<T>(span, to, Map.unmodifiable(decided)),
          ),
        );
  }

  Result<_Parts<T>> _unmark(Marker marker) {
    final entry = _index.get(marker);
    if (entry == null) {
      return Failure(Kind.missing, 'unmark: $marker is not present');
    }
    var parts = _parts;
    if (entry.start == entry.end) {
      final tree = _tree(entry.start);
      parts = _with(
        parts,
        entry.start,
        tree.remove(marker, entry.first, entry.last),
      );
    } else {
      parts = _with(
        parts,
        entry.start,
        _tree(entry.start).drop(marker, entry.first),
      );
      parts = _with(
        parts,
        entry.end,
        _tree(entry.end).drop(marker, entry.last),
      );
    }
    return Success((
      content: parts.content,
      right: parts.right,
      left: parts.left,
      index: _index.remove(marker),
      keys: _rekeyed(_keys, marker, entry.attributes.keys, const []),
    ));
  }

  Result<_Parts<T>> _update(Marker marker, Map<String, Value> attributes) {
    final entry = _index.get(marker);
    if (entry == null) {
      return Failure(Kind.missing, 'update: $marker is not present');
    }
    return Success((
      content: _content,
      right: _right,
      left: _left,
      index: _index.put(
        marker,
        _Entry(entry.first, entry.last, entry.start, entry.end, attributes),
      ),
      keys: _rekeyed(
        _keys,
        marker,
        [
          for (final key in entry.attributes.keys)
            if (!attributes.containsKey(key)) key,
        ],
        [
          for (final key in attributes.keys)
            if (!entry.attributes.containsKey(key)) key,
        ],
      ),
    ));
  }

  /// [parts] with the tree for [gravity] replaced by [tree].
  static _Parts<T> _with<T>(
    _Parts<T> parts,
    Gravity gravity,
    Endpoints<Marker> tree,
  ) => (
    content: parts.content,
    right: gravity == Gravity.right ? tree : parts.right,
    left: gravity == Gravity.left ? tree : parts.left,
    index: parts.index,
    keys: parts.keys,
  );

  /// Nothing, or a failure for the first endpoint that disagrees with the
  /// index, or a count of endpoints that does not match it.
  Result<void> _agrees() {
    var starts = 0;
    var ends = 0;
    for (final gravity in Gravity.values) {
      for (final endpoint in _tree(gravity).entries) {
        final entry = _index.get(endpoint.owner);
        if (entry == null) {
          return Failure(
            Kind.invalid,
            'document: ${endpoint.owner} is not indexed',
          );
        }
        final (label, side) = endpoint.start
            ? (entry.first, entry.start)
            : (entry.last, entry.end);
        if (side != gravity || label != endpoint.label) {
          return Failure(
            Kind.invalid,
            'document: ${endpoint.owner} disagrees with the index',
          );
        }
        if (endpoint.start && endpoint.partner != entry.last) {
          return Failure(
            Kind.invalid,
            'document: ${endpoint.owner} has the wrong partner',
          );
        }
        if (endpoint.start) {
          starts++;
        } else {
          ends++;
        }
      }
    }
    if (starts != _index.length || ends != _index.length) {
      return Failure(
        Kind.invalid,
        'document: ${_index.length} markers, $starts starts, $ends ends',
      );
    }
    // Every marker under a key says it, and every key a marker says has
    // it: as many pairs both ways.
    var keyed = 0;
    for (final MapEntry(:key, value: held) in _keys.entries) {
      Marker? stray;
      held.visit((marker, _) {
        if (_index.get(marker)?.attributes.containsKey(key) != true) {
          stray = marker;
        }
        keyed++;
      });
      if (stray != null) {
        return Failure(
          Kind.invalid,
          'document: $stray is keyed under $key but does not say it',
        );
      }
    }
    var said = 0;
    _index.visit((_, entry) {
      said += entry.attributes.keys.where(_keys.containsKey).length;
    });
    if (keyed != said) {
      return Failure(
        Kind.invalid,
        'document: $keyed markers keyed, $said keys said',
      );
    }
    return const Success(null);
  }

  /// This document as version 0: the same items, ranges, and markers, with
  /// no history, and every endpoint label spaced evenly again.
  ///
  /// Labels lengthen as ranges are marked into the same gaps; compacting
  /// shortens them to what the number of endpoints needs, one digit for
  /// fewer than 65,536 in each gravity. Items that editing left in many
  /// small chunks are put in full ones. The result does not reach any
  /// earlier version, so those can be reclaimed once nothing else holds
  /// them. `O(m)` for `m` ranges, plus a count of the chunks, or `O(n)` for
  /// `n` items where they are put in full ones.
  Document<T> compact() {
    final _Held held = (markers: [], starts: [], ends: [], attributes: []);
    _index.visit((marker, entry) {
      held.markers.add(marker);
      held.starts.add(entry.start);
      held.ends.add(entry.end);
      held.attributes.add(entry.attributes);
    });
    final slots = _Slots(held.markers);
    ({List<int> positions, List<int> ends}) placed(Endpoints<Marker> tree) {
      final positions = <int>[];
      final ends = <int>[];
      tree.visit((point, position) {
        positions.add(position);
        ends.add(slots.of(point.owner) * 2 + (point.start ? 0 : 1));
      });
      return (positions: positions, ends: ends);
    }

    return Document._(
      _laid(_content.compact(), held, placed(_right), placed(_left), _keys),
      0,
      null,
      null,
    );
  }

  /// The range from [start] to [end] as read: an end before its start reads
  /// as zero-length at the start.
  // Every range's attributes here were made unmodifiable as they were
  // marked or updated, so a range read from them shares them.
  static ARange _read(int start, int end, Map<String, Value> attributes) =>
      sharing(start, end < start ? 0 : end - start, attributes);

  /// The current range for [marker], or `null` when it is not marked in
  /// this version.
  ARange? resolve(Marker marker) {
    final entry = _index.get(marker);
    return entry == null
        ? null
        : _ended(
            marker,
            entry,
            _tree(entry.start).position(entry.first, marker)!,
          );
  }

  /// The current range for [marker], whose index entry is [entry] and whose
  /// start is at [start].
  ARange _ended(Marker marker, _Entry entry, int start) => _read(
    start,
    _tree(entry.end).position(entry.last, marker)!,
    entry.attributes,
  );

  /// The current range for each of [markers], in their order, each `null`
  /// where it is not marked in this version.
  ///
  /// Where they are many against the document's ranges, their positions
  /// are read off one walk over both endpoint trees, in time linear in the
  /// ranges, rather than found by a descent for each endpoint.
  List<ARange?> resolveAll(List<Marker> markers) {
    if (markers.length * 16 < _index.length) {
      return [for (final marker in markers) resolve(marker)];
    }
    final slots = _Slots(markers);
    final entries = List<_Entry?>.filled(markers.length, null);
    _index.visit((marker, entry) {
      final slot = slots.of(marker);
      if (slot >= 0) {
        entries[slot] = entry;
      }
    });
    final (:starts, :ends, order: _) = _spots(slots, markers.length);
    ARange? read(int slot) => switch (entries[slot]) {
      null => null,
      final entry => _read(starts[slot], ends[slot], entry.attributes),
    };
    // One listed with another isolate's of the same number has no slot.
    return [
      for (final marker in markers)
        switch (slots.of(marker)) {
          -1 => resolve(marker),
          final slot => read(slot),
        },
    ];
  }

  /// Where the ranges of the markers in [slots], [count] of them, start and
  /// end, by slot, and the slots in the order their starts are found: by
  /// position, those of right gravity first.
  ({List<int> starts, List<int> ends, List<int> order}) _spots(
    _Slots slots,
    int count,
  ) {
    final starts = List.filled(count, 0);
    final ends = List.filled(count, 0);
    final order = <int>[];
    for (final tree in [_right, _left]) {
      tree.visit((point, position) {
        final slot = slots.of(point.owner);
        if (slot >= 0) {
          (point.start ? starts : ends)[slot] = position;
          if (point.start) {
            order.add(slot);
          }
        }
      });
    }
    return (starts: starts, ends: ends, order: order);
  }

  /// The gravity of each endpoint of [marker], or `null` when it is not
  /// marked in this version.
  ({Gravity start, Gravity end})? gravity(Marker marker) {
    final entry = _index.get(marker);
    return entry == null ? null : (start: entry.start, end: entry.end);
  }

  /// Every range containing [position], in start order, with its
  /// attributes.
  ///
  /// A range contains the positions from its start up to, but not
  /// including, its end, so a zero-length range contains none.
  Ranges at(int position) => _ranges(_containing(position));

  /// The ranges of [pairs], in start order.
  Ranges _ranges(List<(Marker, ARange)> pairs) =>
      Ranges.of([for (final (_, range) in _ordered(pairs)) range]);

  /// Every range containing [position], with its marker, in the order of
  /// their starts in each tree.
  List<(Marker, ARange)> _containing(int position) {
    final right = _right.boundary(position);
    final left = _left.boundary(position);
    return [
      for (final (tree, other) in [(_right, left), (_left, right)])
        for (final marker in tree.containing(position, other))
          (marker, resolve(marker)!),
    ];
  }

  /// Every range starting strictly after [from] and before [to], with its
  /// marker, in the order of their starts in each tree.
  List<(Marker, ARange)> _starting(int from, int to) {
    final found = <(Marker, ARange)>[];
    for (final tree in [_right, _left]) {
      tree.starting(from, to, (marker, start) {
        found.add((marker, _ended(marker, _index.get(marker)!, start)));
      });
    }
    return found;
  }

  /// Every range that overlaps [range], as [Range.overlaps] defines it, in
  /// start order, with its attributes.
  ///
  /// A range starting at or before `range.start` overlaps when it contains
  /// that position, which [at] finds; one starting strictly inside [range]
  /// always overlaps. So the cost follows the ranges found, not the ranges
  /// elsewhere.
  Ranges overlapping(Range range) => _ranges([
    for (final pair in _containing(range.start))
      if (pair.$2.overlaps(range)) pair,
    ..._starting(range.start, range.end),
  ]);

  /// Every marked range lying within [region], its ends included, with its
  /// marker, in start order.
  ///
  /// Ranges are read as [resolve] reads them, so an inverted range counts
  /// at its start. The candidates are the ranges starting in [region], so
  /// the cost follows those found and those starting in [region] that end
  /// after it.
  List<(Marker, ARange)> within(Range region) => _ordered([
    // Positions are integers, so starts strictly between start - 1 and
    // end + 1 are the starts in the region, its ends included.
    for (final pair in _starting(
      region.start - 1,
      // Within the items, as past the greatest integer there is none.
      min(region.end, length) + 1,
    ))
      if (pair.$2.end <= region.end) pair,
  ]);

  /// Every marked range that starts before [position] and ends after it,
  /// with its marker, in start order. A range starting or ending at
  /// [position] does not cross it.
  ///
  /// The candidates are those [at] finds, so the cost is the same.
  List<(Marker, ARange)> crossing(int position) => _ordered([
    for (final pair in _containing(position))
      if (pair.$2.start < position) pair,
  ]);

  /// Every marked range whose attributes say [key], with its marker, in
  /// start order.
  ///
  /// For a key the document was made to index, found by key, so the cost
  /// follows the ranges found: `O(k log n)` for `k` of them among `n`. For
  /// any other, a walk of every range.
  List<(Marker, ARange)> having(String key) {
    final held = _keys[key];
    if (held == null) {
      return List.unmodifiable([
        for (final pair in markers)
          if (pair.$2.attributes.containsKey(key)) pair,
      ]);
    }
    final found = <(Marker, ARange)>[];
    held.visit((marker, _) => found.add((marker, resolve(marker)!)));
    // Found in the order they were made, so ties are put in that of the
    // trees, which every other query reads.
    return UnmodifiableListView(
      stable<(Marker, ARange)>(found, (a, b) {
        final by = byStart(a.$2, b.$2);
        if (by != 0) {
          return by;
        }
        final (one, other) = (_index.get(a.$1)!, _index.get(b.$1)!);
        return one.start == other.start
            ? one.first.compareTo(other.first)
            : one.start == Gravity.right
            ? -1
            : 1;
      }),
    );
  }

  /// The attribute keys this document indexes, which [having] finds by key.
  Iterable<String> get indexed => _keys.keys;

  /// [pairs] in start order: by start, then by length, ties as found.
  static List<(Marker, ARange)> _ordered(List<(Marker, ARange)> pairs) =>
      // A view, since copying a list of records checks the type of each.
      UnmodifiableListView(
        stable<(Marker, ARange)>(pairs, (a, b) => byStart(a.$2, b.$2)),
      );

  /// Every range in this version, in start order, with its attributes.
  Ranges get ranges => Ranges.of([for (final (_, range) in markers) range]);

  /// Every marker in this version with its current range, in the order of
  /// [ranges]: by start, then by length.
  List<(Marker, ARange)> get markers {
    final held = <Marker>[];
    final entries = <_Entry>[];
    _index.visit((marker, entry) {
      held.add(marker);
      entries.add(entry);
    });
    final (:starts, :ends, :order) = _spots(_Slots(held), held.length);
    return _ordered([
      for (final slot in order)
        (held[slot], _read(starts[slot], ends[slot], entries[slot].attributes)),
    ]);
  }

  @override
  int get length => _content.length;

  @override
  Iterable<T> get items => _content.items;

  @override
  T? item(int position) => _content.item(position);

  /// The items from [start], without ranges or history.
  @override
  Items<T> slice(int start, int length) =>
      Items.of(_content.slice(start, length));

  /// The next version with [other] appended. Ranges in this document are
  /// kept; ranges in [other] are not.
  @override
  Result<Document<T>> concat(Sequence<T> other) => apply(Insert(length, other));

  /// The next version with [item] inserted before [position].
  @override
  Result<Document<T>> insert(int position, T item) =>
      apply(Insert(position, Items.of([item])));

  /// The next version without the item at [position].
  @override
  Result<Document<T>> delete(int position) {
    if (position < 0 || position >= length) {
      return Failure.bounds('delete', position);
    }
    return apply(Delete(extent(position, 1)));
  }

  /// The items not in [other], without ranges or history.
  @override
  Items<T> diff(Sequence<Object?> other) => Items.of(items).diff(other);

  /// The items followed by those of [other] not already present, without
  /// ranges or history.
  @override
  Result<Items<T>> union(Sequence<T> other) => Items.of(items).union(other);

  /// The items also in [other], without ranges or history.
  @override
  Items<T> intersect(Sequence<Object?> other) =>
      Items.of(items).intersect(other);
}

/// Version 0 of [fresh]'s items with every one of [marks] placed: what
/// `fresh.transact(marks).compact()` gives, for a [fresh] document holding
/// no marks. For the library; hidden from the public `libara` library.
///
/// Placing several marks at once already labels their endpoints evenly,
/// which is all compacting would do besides dropping the history, so the
/// history is dropped and nothing is built twice.
Result<Document<T>> placed<T>(Document<T> fresh, List<Mark<T>> marks) => fresh
    .transact(marks)
    .map(
      (document) => marks.length > 1 && fresh._index.length == 0
          ? Document._(document._parts, 0, null, null)
          : document.compact(),
    );

/// Where the range [marker] marks in [document] starts: what its `resolve`
/// gives, without finding where it ends. For the library; hidden from the
/// public `libara` library.
int begun(Document<Object?> document, Marker marker) {
  final entry = document._index.get(marker)!;
  return document._tree(entry.start).position(entry.first, marker)!;
}

/// Whether [document] keeps its invariants: the content tree and both
/// endpoint trees keep their own, and the marker index and the trees agree,
/// with one start and one end per indexed marker, in the tree its gravity
/// names, under the labels the index records. A [Kind.invalid] failure
/// names the first that does not.
///
/// A diagnostic for tests. Hidden from the public `libara` library.
Result<void> check<T>(Document<T> document) => document._content
    .check()
    .flatMap((_) => document._right.check())
    .flatMap((_) => document._left.check())
    .flatMap((_) => document._agrees());

/// A place for each of a list of markers, by its index there, found without
/// hashing where they were made close together, as most are.
final class _Slots {
  /// A slot for each of [markers]: the last index of one listed twice.
  _Slots(this.markers) {
    if (markers.isEmpty) {
      return;
    }
    var (low, high) = (markers[0].sequence, markers[0].sequence);
    for (final marker in markers) {
      low = min(low, marker.sequence);
      high = max(high, marker.sequence);
    }
    // A table as long as the spread of their numbers, unless they are few
    // for it: markers may have been made any time apart.
    if (high - low < markers.length * 8 + 64) {
      _low = low;
      _table = List.filled(high - low + 1, -1);
      for (var slot = 0; slot < markers.length; slot++) {
        _table[markers[slot].sequence - low] = slot;
      }
    } else {
      for (var slot = 0; slot < markers.length; slot++) {
        _sparse[markers[slot].sequence] = slot;
      }
    }
  }

  final List<Marker> markers;

  int _low = 0;
  List<int> _table = const [];
  final _sparse = <int, int>{};

  /// The slot of [marker], or -1 for one that has none.
  int of(Marker marker) {
    final at = marker.sequence - _low;
    final slot = _table.isEmpty
        ? _sparse[marker.sequence] ?? -1
        : at < 0 || at >= _table.length
        ? -1
        : _table[at];
    // Another isolate's marker can have the same number.
    return slot >= 0 && identical(markers[slot], marker) ? slot : -1;
  }
}

/// Commands applied together in a version's history, linked to those applied
/// before them in the same version.
final class _Log<T> {
  const _Log(this.run, this.before);

  final List<Command<T>> run;
  final _Log<T>? before;
}

/// Measures of a document of code points, for the coordinate module:
/// UTF-16 units and line ends, cached by its content tree. Not exported
/// from the package.
extension DocumentMeasures on Document<int> {
  /// The measure of every item, or `null` for no items.
  ({int units, int ends, int first, int last})? get measure => _content.measure;

  /// The measure of the items before [position], which must be in
  /// `0..length`, or `null` for none.
  ({int units, int ends, int first, int last})? prefix(int position) =>
      _content.before(position);

  /// The position whose items before it take [units] UTF-16 units, with
  /// `true`, or the position of the item whose units hold [units] inside
  /// them, with `false`. [units] must be in `0..measure.units`.
  (int, bool) located(int units) => _content.at(units);

  /// The position of the item that completes the [count]th line end, for
  /// [count] in `1..measure.ends`.
  int ending(int count) => _content.end(count);
}

/// The default for a move: every range crossing an edge of what is moved
/// makes it fail.
Crossing _refused(ARange range) => Crossing.refuse;
