import 'command.dart';
import 'priority.dart' as priorities;
import 'treap.dart';
import 'treap.dart' as treap show visit;

/// Whether each of [markers] was made after the one before it, so that
/// they are distinct and in the order an [Index] keeps them.
bool ascending(List<Marker> markers) {
  for (var at = 1; at < markers.length; at++) {
    if (markers[at - 1].sequence >= markers[at].sequence) {
      return false;
    }
  }
  return true;
}

/// A persistent map from [Marker] to [V]: a treap keyed by each marker's
/// sequence number.
///
/// Every change copies one path and shares the rest, so earlier indexes
/// stay valid and unchanged.
final class Index<V> {
  const Index._(this._root);

  /// An index with no markers.
  const Index.empty() : this._(null);

  /// An index of [markers], each distinct, each with its place in [values],
  /// built in one pass after sorting them by marker.
  factory Index.of(List<Marker> markers, List<V> values) {
    // Markers made together come in the order they were made, so most
    // lists need no sorting.
    final order = ascending(markers)
        ? null
        : (List.generate(markers.length, (index) => index)
            ..sort((a, b) => markers[a].sequence - markers[b].sequence));
    final ranks = [for (final _ in markers) priorities.priority()];
    return Index._(
      assembled(ranks, (index, _, left, right) {
        final at = order == null ? index : order[index];
        return _Node(markers[at], values[at], ranks[index], left, right);
      }),
    );
  }

  final _Node<V>? _root;

  /// The number of markers.
  int get length => _root?.size ?? 0;

  /// The value for [marker], or `null` when it is absent.
  V? get(Marker marker) {
    var node = _root;
    while (node != null) {
      final order = marker.sequence - node.sequence;
      if (order == 0) {
        // Another isolate's marker can have the same number.
        return identical(node.marker, marker) ? node.value : null;
      }
      node = order < 0 ? node.left : node.right;
    }
    return null;
  }

  /// Whether [marker] is present.
  bool contains(Marker marker) => get(marker) != null;

  /// Whether a marker with the number of [marker] is present: that one, or
  /// another isolate's, which this index could not tell apart by order.
  bool taken(Marker marker) =>
      sought(_root, (node) => marker.sequence - node.sequence) != null;

  /// A copy with [marker] mapped to [value], replacing any earlier value.
  Index<V> put(Marker marker, V value) {
    int order(_Node<V> node) => marker.sequence - node.sequence;
    return Index._(
      sought(_root, order) == null
          ? placed(
              _root,
              _Node(marker, value, priorities.priority(), null, null),
              order,
            )
          : replaced(
              _root,
              order,
              (node) =>
                  _Node(marker, value, node.priority, node.left, node.right),
            ),
    );
  }

  /// A copy without [marker]: this index when it is absent.
  Index<V> remove(Marker marker) {
    int order(_Node<V> node) => marker.sequence - node.sequence;
    return !contains(marker)
        ? this
        : Index._(
            replaced(_root, order, (node) => join(node.left, node.right)),
          );
  }

  /// [each] called with every marker and its value, in sequence order,
  /// making nothing for each.
  void visit(void Function(Marker marker, V value) each) =>
      treap.visit(_root, (node) => each(node.marker, node.value));
}

final class _Node<V> extends Node<_Node<V>> {
  _Node(this.marker, this.value, this.priority, this.left, this.right)
    : sequence = marker.sequence,
      size = 1 + (left?.size ?? 0) + (right?.size ?? 0);

  final Marker marker;

  /// The marker's, kept here so that a descent reads one object a level.
  final int sequence;
  final V value;
  @override
  final int priority;
  @override
  final _Node<V>? left;
  @override
  final _Node<V>? right;
  final int size;

  @override
  _Node<V> make(_Node<V>? left, _Node<V>? right) =>
      _Node(marker, value, priority, left, right);
}
