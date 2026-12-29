import '../sequence/sequence.dart';
import 'label.dart';
import 'priority.dart' as priorities;
import 'treap.dart';

/// One endpoint of a range, with its absolute position, as listed by
/// [Endpoints.entries]. A start endpoint carries its end's label as
/// [partner].
typedef Endpoint<O> = ({
  int position,
  Label label,
  O owner,
  bool start,
  Label? partner,
});

/// What an endpoint is, whatever its position: which end of [owner]'s range
/// it is, and the [label] that finds it.
final class Point<O> {
  /// An endpoint of [owner]'s range, its start where [start].
  Point(
    this.label,
    this.owner, {
    required this.start,
    this.partner,
    this.elsewhere = false,
  });

  /// The label that finds it, which fixes its place in the tree's order.
  final Label label;

  /// Whose range it belongs to.
  final O owner;

  /// Whether it is the range's start rather than its end.
  final bool start;

  /// For a start, the label of its range's end.
  final Label? partner;

  /// Whether the range's other endpoint lives in another tree.
  final bool elsewhere;

  /// Its node's priority.
  final int priority = priorities.priority();
}

/// Where no position is: past every one a sequence can have, and exact on
/// the web.
const _past = 0x1FFFFFFFFFFFFF;

/// A persistent treap of range endpoints in position order.
///
/// Each node stores its position relative to its parent, and a root stores
/// its absolute position, so moving a whole subtree is one change at its
/// root. A node flagged as flat places every endpoint below it at its own
/// position, which collapses a run of endpoints in one step.
///
/// Every endpoint also has a [Label]. Edits never reorder endpoints, so
/// labels stay in tree order forever, and an endpoint can be found by label
/// after any number of edits.
///
/// Every edit is one descent that carries absolute positions down and makes
/// each node on its path once, relative to the parent it ends up under.
final class Endpoints<O> {
  const Endpoints._(this._root);

  /// A tree with no endpoints.
  const Endpoints.empty() : this._(null);

  /// A tree of [endpoints], given in tree order, each with whether its
  /// partner lives in another tree.
  ///
  /// The positions must never decrease and the labels must increase, as in
  /// [entries].
  factory Endpoints.of(Iterable<(Endpoint<O>, bool)> endpoints) {
    final all = endpoints.toList();
    return Endpoints.built(
      [for (final (endpoint, _) in all) endpoint.position],
      [
        for (final (endpoint, elsewhere) in all)
          Point(
            endpoint.label,
            endpoint.owner,
            start: endpoint.start,
            partner: endpoint.partner,
            elsewhere: elsewhere,
          ),
      ],
    );
  }

  /// A tree of [points], in tree order, each at its place in [positions],
  /// built in one pass: as for [Endpoints.of].
  factory Endpoints.built(List<int> positions, List<Point<O>> points) =>
      Endpoints._(
        assembled(
          [for (final point in points) point.priority],
          // Each made once, its position stored relative to its parent's.
          (index, parent, left, right) => _Node(
            points[index],
            parent < 0
                ? positions[index]
                : positions[index] - positions[parent],
            false,
            left,
            right,
          ),
        ),
      );

  final _Node<O>? _root;

  /// Every endpoint in order.
  Iterable<Endpoint<O>> get entries {
    final found = <Endpoint<O>>[];
    visit(
      (point, position) => found.add((
        position: position,
        label: point.label,
        owner: point.owner,
        start: point.start,
        partner: point.partner,
      )),
    );
    return found;
  }

  /// [each] called with every endpoint and its absolute position, in order,
  /// making nothing for each.
  void visit(void Function(Point<O> point, int position) each) {
    void walk(_Node<O> node, int at, bool flat) {
      if (node.left case final left?) {
        walk(left, flat ? at : at + left.offset, flat || left.flat);
      }
      each(node.point, at);
      if (node.right case final right?) {
        walk(right, flat ? at : at + right.offset, flat || right.flat);
      }
    }

    if (_root case final root?) {
      walk(root, root.offset, root.flat);
    }
  }

  /// The two endpoints of a range from [start] to [end], owned by [owner],
  /// and the labels that find them again.
  ///
  /// Each endpoint goes after every endpoint already at its position, so the
  /// start always precedes the end. A negative [start] or an [end] before
  /// [start] is a [Kind.invalid] failure.
  Result<(Endpoints<O>, Label, Label)> add(O owner, int start, int end) {
    if (start < 0 || end < start) {
      return Failure(
        Kind.invalid,
        'endpoints: invalid range from $start to $end',
      );
    }
    final (low, high) = _neighbours(start);
    return Label.between(low, high).flatMap((first) {
      final (below, above) = _neighbours(end);
      final floor = below == null || below.compareTo(first) < 0 ? first : below;
      return Label.between(floor, above).map(
        (last) => (
          _placed(
            Point(first, owner, start: true, partner: last),
            start,
          )._placed(Point(last, owner, start: false), end),
          first,
          last,
        ),
      );
    });
  }

  /// One endpoint at [position], owned by [owner], and the label that finds
  /// it again.
  ///
  /// For a range whose other endpoint lives in another tree. A start
  /// endpoint takes the [partner] label of its end in that other tree. The
  /// endpoint goes after every endpoint already at [position]. A negative
  /// [position] is a [Kind.invalid] failure.
  Result<(Endpoints<O>, Label)> put(
    O owner,
    int position,
    bool start, {
    Label? partner,
  }) {
    if (position < 0) {
      return Failure(Kind.invalid, 'endpoints: position $position is negative');
    }
    final (low, high) = _neighbours(position);
    return Label.between(low, high).map(
      (label) => (
        _placed(
          Point(label, owner, start: start, partner: partner, elsewhere: true),
          position,
        ),
        label,
      ),
    );
  }

  /// A copy with [point] after every endpoint at or before [position].
  Endpoints<O> _placed(Point<O> point, int position) => Endpoints._(
    _put(_root, _root?.offset ?? 0, _root?.flat ?? false, 0, point, position),
  );

  /// Whether the tree keeps its invariants: labels strictly increase and
  /// positions never decrease in tree order, no position is negative, no
  /// node outranks its parent, and every cached partner summary matches
  /// its subtree. A [Kind.invalid] failure names the first that does not.
  Result<void> check() {
    Endpoint<O>? last;
    for (final endpoint in entries) {
      if (endpoint.position < 0) {
        return Failure(
          Kind.invalid,
          'endpoints: ${endpoint.label} is at ${endpoint.position}',
        );
      }
      if (last != null &&
          (endpoint.label.compareTo(last.label) <= 0 ||
              endpoint.position < last.position)) {
        return Failure(
          Kind.invalid,
          'endpoints: ${endpoint.label} is out of order after ${last.label}',
        );
      }
      last = endpoint;
    }
    return heap(_root, 'endpoints').flatMap((_) => _verify(_root)).map((_) {});
  }

  /// The label of the last endpoint at or before [position], or `null` when
  /// there is none.
  ///
  /// Every endpoint with a greater label lies after [position].
  Label? boundary(int position) => _neighbours(position).$1;

  /// The label of the last endpoint at or before [position], and of the
  /// first after it.
  (Label?, Label?) _neighbours(int position) {
    Label? low;
    Label? high;
    var node = _root;
    var at = node?.offset ?? 0;
    var flat = node?.flat ?? false;
    while (node != null) {
      if (at <= position) {
        low = node.point.label;
        node = node.right;
      } else {
        high = node.point.label;
        node = node.left;
      }
      if (node != null && !flat) {
        at += node.offset;
        flat = node.flat;
      }
    }
    return (low, high);
  }

  /// The owners of every range whose start is in this tree and that
  /// contains [position], meaning its start is at or before [position] and
  /// its end is after it, in tree order.
  ///
  /// A range's end may live in this tree or in another; [other] is that
  /// other tree's [boundary] for [position], where `null` means none of its
  /// endpoints is at or before [position]. Only subtrees whose greatest end
  /// label can pass a boundary are visited, so this costs expected
  /// O(log m) for each range found, and less where they lie together.
  List<O> containing(int position, Label? other) {
    final found = <O>[];
    final own = boundary(position);
    if (own == null) {
      return found;
    }
    // An end lies after position when its label is past the boundary of the
    // tree that holds it.
    bool after(Label? label, bool elsewhere) {
      if (label == null) {
        return false;
      }
      final limit = elsewhere ? other : own;
      return limit == null || label.compareTo(limit) > 0;
    }

    void walk(_Node<O>? node) {
      if (node == null ||
          (!after(node.reach, false) && !after(node.beyond, true))) {
        return;
      }
      final point = node.point;
      final order = point.label.compareTo(own);
      walk(node.left);
      if (order <= 0 && point.start && after(point.partner, point.elsewhere)) {
        found.add(point.owner);
      }
      if (order < 0) {
        walk(node.right);
      }
    }

    walk(_root);
    return found;
  }

  /// [each] called with the owner and position of every start endpoint
  /// strictly after [from] and before [to], in tree order.
  ///
  /// Positions never decrease in tree order, so a subtree left of a node at
  /// or before [from], or right of one at or after [to], is skipped, and so
  /// is a subtree holding no start: this costs O(log m) for each start in
  /// the interval, and none for the ends there.
  void starting(int from, int to, void Function(O owner, int start) each) {
    void walk(_Node<O>? node, int above, bool level) {
      if (node == null || !node.starts) {
        return;
      }
      final at = level ? above : above + node.offset;
      final flat = level || node.flat;
      if (at > from) {
        walk(node.left, at, flat);
        if (at < to && node.point.start) {
          each(node.point.owner, at);
        }
      }
      if (at < to) {
        walk(node.right, at, flat);
      }
    }

    walk(_root, 0, false);
  }

  /// The absolute position of the endpoint with [label], or `null` when it
  /// is absent or has a different [owner].
  int? position(Label label, O owner) {
    var node = _root;
    var at = 0;
    var flat = false;
    while (node != null) {
      if (!flat) {
        at += node.offset;
        flat = node.flat;
      }
      final order = node.order(label);
      if (order == 0) {
        return identical(node.point.owner, owner) ? at : null;
      }
      node = order < 0 ? node.left : node.right;
    }
    return null;
  }

  /// A copy without the endpoint labelled [label].
  ///
  /// Unchanged unless it is present and belongs to [owner].
  Endpoints<O> drop(O owner, Label label) {
    final root = _root;
    return root == null || position(label, owner) == null
        ? this
        : Endpoints._(_cut(root, root.offset, root.flat, 0, label));
  }

  /// A copy without the endpoints labelled [first] and [last].
  ///
  /// Unchanged unless both are present and belong to [owner].
  Endpoints<O> remove(O owner, Label first, Label last) =>
      position(last, owner) == null
      ? this
      : switch (drop(owner, first)) {
          final rest => identical(rest, this) ? this : rest.drop(owner, last),
        };

  /// A copy with every endpoint in `[from, to)` moved to [at], and every
  /// endpoint at or after [to] moved by [count]: what every edit of a
  /// sequence's items does to positions in it. No endpoint may pass
  /// another, so `from - 1 <= at <= to + count`.
  ///
  /// The labels stay, so the nodes keep their summaries, and a subtree that
  /// lies wholly on one side of an edge changes only at its root.
  Endpoints<O> carry(int from, int to, int at, int count) {
    /// [node], which was at [old] and has every position below it in
    /// `[low, high]`, under a parent now at [above].
    _Node<O>? walk(_Node<O>? node, int old, int above, int low, int high) {
      if (node == null) {
        return null;
      }
      if (high < from) {
        return node.at(old - above, node.flat);
      }
      if (low >= to) {
        return node.at(old + count - above, node.flat);
      }
      final now = old < from
          ? old
          : old < to
          ? at
          : old + count;
      if (node.flat || (low >= from && high < to)) {
        return node.at(now - above, true);
      }
      final (left, right) = (node.left, node.right);
      return node._over(
        now - above,
        left == null ? null : walk(left, old + left.offset, now, low, old),
        right == null ? null : walk(right, old + right.offset, now, old, high),
      );
    }

    final root = _root;
    return root == null
        ? this
        : Endpoints._(walk(root, root.offset, 0, -1, _past));
  }

  /// A copy with every endpoint at or after [at] moved by [count].
  Endpoints<O> shift(int at, int count) => carry(at, at, at, count);

  /// A copy with every endpoint in `[from, to)` moved to [from], and every
  /// endpoint at or after [to] moved back by `to - from`.
  Endpoints<O> collapse(int from, int to) => carry(from, to, from, from - to);
}

final class _Node<O> extends Node<_Node<O>> {
  /// [point] over [left] and [right], its summaries made from theirs.
  _Node(this.point, this.offset, this.flat, this.left, this.right)
    : head = point.label.head,
      reach = _greatest(
        _greatest(left?.reach, right?.reach),
        point.elsewhere ? null : point.partner,
      ),
      beyond = _greatest(
        _greatest(left?.beyond, right?.beyond),
        point.elsewhere ? point.partner : null,
      ),
      starts =
          point.start || (left?.starts ?? false) || (right?.starts ?? false);

  _Node._(
    this.point,
    this.offset,
    this.flat,
    this.left,
    this.right,
    this.reach,
    this.beyond,
    this.starts,
  ) : head = point.label.head;

  /// The endpoint here.
  final Point<O> point;

  /// The label's [Label.head], kept here so that a descent by label reads
  /// one object a level.
  final int head;

  /// Whether [label] comes before this node's, is it, or comes after it: a
  /// negative number, zero, or a positive one.
  int order(Label label) {
    final by = label.head - head;
    return by != 0 ? by : label.compareTo(point.label);
  }

  /// The position relative to the parent, or absolute for a root.
  final int offset;

  /// Whether every node below this one sits at this node's position.
  final bool flat;

  @override
  final _Node<O>? left;
  @override
  final _Node<O>? right;

  /// The greatest end label in this tree among the start endpoints in this
  /// subtree.
  ///
  /// Labels never change on an edit of items, so neither does this.
  final Label? reach;

  /// The greatest end label in another tree among the start endpoints in
  /// this subtree.
  final Label? beyond;

  /// Whether this subtree holds a start endpoint.
  final bool starts;

  @override
  int get priority => point.priority;

  @override
  _Node<O> make(_Node<O>? left, _Node<O>? right) =>
      _Node(point, offset, flat, left, right);

  /// This node at [offset] from its parent, [flat] or not, with what is
  /// below it as it is.
  _Node<O> at(int offset, bool flat) =>
      offset == this.offset && flat == this.flat
      ? this
      : _Node._(point, offset, flat, left, right, reach, beyond, starts);

  /// This node, not flat, at [offset] over [left] and [right], which hold
  /// the endpoints its children do.
  _Node<O> _over(int offset, _Node<O>? left, _Node<O>? right) =>
      offset == this.offset &&
          identical(left, this.left) &&
          identical(right, this.right)
      ? this
      : _Node._(point, offset, false, left, right, reach, beyond, starts);

  /// This node, not flat, at [offset] over [left] and [right], which hold
  /// what its children do and [added] as well.
  _Node<O> _with(int offset, _Node<O>? left, _Node<O>? right, Point<O> added) =>
      _Node._(
        point,
        offset,
        false,
        left,
        right,
        added.elsewhere ? reach : _greatest(reach, added.partner),
        added.elsewhere ? _greatest(beyond, added.partner) : beyond,
        starts || added.start,
      );
}

/// [child], where its parent was flat, once the parent no longer is: at its
/// position, with everything below.
_Node<O>? _level<O>(_Node<O>? child, bool flat) =>
    flat ? child?.at(0, true) : child;

/// Where [child] stands below a parent at [at], [flat] or not.
int _place<O>(_Node<O>? child, int at, bool flat) =>
    flat || child == null ? at : at + child.offset;

/// [node], at [at] and [flat] or not, with [point] after every endpoint at
/// or before [position], under a parent at [above].
///
/// The endpoint goes above the first node of no higher priority, so only
/// that node's subtree is split.
_Node<O> _put<O>(
  _Node<O>? node,
  int at,
  bool flat,
  int above,
  Point<O> point,
  int position,
) {
  if (node == null) {
    return _Node(point, position - above, false, null, null);
  }
  if (node.priority <= point.priority) {
    final (low, high) = _split(node, at, flat, position, position, position);
    return _Node(point, position - above, false, low, high);
  }
  final (left, right) = (node.left, node.right);
  return at <= position
      ? node._with(
          at - above,
          _level(left, flat),
          _put(
            right,
            _place(right, at, flat),
            flat || (right?.flat ?? false),
            at,
            point,
            position,
          ),
          point,
        )
      : node._with(
          at - above,
          _put(
            left,
            _place(left, at, flat),
            flat || (left?.flat ?? false),
            at,
            point,
            position,
          ),
          _level(right, flat),
          point,
        );
}

/// [node], at [at] and [flat] or not, split into the endpoints at or before
/// [position], under a parent at [lower], and the rest, under one at
/// [upper].
(_Node<O>?, _Node<O>?) _split<O>(
  _Node<O>? node,
  int at,
  bool flat,
  int position,
  int lower,
  int upper,
) {
  if (node == null) {
    return (null, null);
  }
  if (flat) {
    return at <= position
        ? (node.at(at - lower, true), null)
        : (null, node.at(at - upper, true));
  }
  if (at <= position) {
    final right = node.right;
    final (low, high) = _split(
      right,
      _place(right, at, false),
      right?.flat ?? false,
      position,
      at,
      upper,
    );
    return (_Node(node.point, at - lower, false, node.left, low), high);
  }
  final left = node.left;
  final (low, high) = _split(
    left,
    _place(left, at, false),
    left?.flat ?? false,
    position,
    lower,
    at,
  );
  return (low, _Node(node.point, at - upper, false, high, node.right));
}

/// [node], at [at] and [flat] or not, without the endpoint labelled
/// [label], which is below it or is it, under a parent at [above].
_Node<O>? _cut<O>(_Node<O> node, int at, bool flat, int above, Label label) {
  final (left, right) = (node.left, node.right);
  final (from, to) = (_place(left, at, flat), _place(right, at, flat));
  final (level, even) = (
    flat || (left?.flat ?? false),
    flat || (right?.flat ?? false),
  );
  final order = node.order(label);
  return order == 0
      ? _join(left, from, level, right, to, even, above)
      : order < 0
      ? _Node(
          node.point,
          at - above,
          false,
          _cut(left!, from, level, at, label),
          _level(right, flat),
        )
      : _Node(
          node.point,
          at - above,
          false,
          _level(left, flat),
          _cut(right!, to, even, at, label),
        );
}

/// [left], at [from] and [level] or not, joined before [right], at [to] and
/// [even] or not, under a parent at [above].
_Node<O>? _join<O>(
  _Node<O>? left,
  int from,
  bool level,
  _Node<O>? right,
  int to,
  bool even,
  int above,
) {
  if (left == null) {
    return right?.at(to - above, even);
  }
  if (right == null) {
    return left.at(from - above, level);
  }
  if (left.priority > right.priority) {
    final next = left.right;
    return _Node(
      left.point,
      from - above,
      false,
      _level(left.left, level),
      _join(
        next,
        _place(next, from, level),
        level || (next?.flat ?? false),
        right,
        to,
        even,
        from,
      ),
    );
  }
  final next = right.left;
  return _Node(
    right.point,
    to - above,
    false,
    _join(
      left,
      from,
      level,
      next,
      _place(next, to, even),
      even || (next?.flat ?? false),
      to,
    ),
    _level(right.right, even),
  );
}

Label? _greatest(Label? a, Label? b) {
  if (a == null) {
    return b;
  }
  if (b == null) {
    return a;
  }
  return a.compareTo(b) >= 0 ? a : b;
}

/// The partner summaries of [node] recomputed from its subtree, or a
/// failure when a node's cached summary disagrees.
Result<(Label?, Label?)> _verify<O>(_Node<O>? node) {
  if (node == null) {
    return const Success((null, null));
  }
  final point = node.point;
  final starts =
      point.start ||
      (node.left?.starts ?? false) ||
      (node.right?.starts ?? false);
  if (starts != node.starts) {
    return Failure(
      Kind.invalid,
      'endpoints: stale start summary at ${point.label}',
    );
  }
  return _verify(node.left).flatMap(
    (left) => _verify(node.right).flatMap((right) {
      final reach = _greatest(
        _greatest(left.$1, right.$1),
        point.elsewhere ? null : point.partner,
      );
      final beyond = _greatest(
        _greatest(left.$2, right.$2),
        point.elsewhere ? point.partner : null,
      );
      if (reach != node.reach || beyond != node.beyond) {
        return Failure(
          Kind.invalid,
          'endpoints: stale partner summary at ${point.label}',
        );
      }
      return Success((reach, beyond));
    }),
  );
}
