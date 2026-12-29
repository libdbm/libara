import '../persistent/priority.dart' as priorities;
import '../persistent/treap.dart';

/// A persistent map from [K] to [V], ordered by a comparison: a treap.
///
/// Every change copies one path and shares the rest, so earlier tables
/// stay valid and unchanged.
final class Table<K, V> {
  const Table._(this._compare, this._root);

  /// A table with no entries, ordered by [compare].
  const Table(int Function(K a, K b) compare) : this._(compare, null);

  final int Function(K a, K b) _compare;
  final _Node<K, V>? _root;

  /// The number of entries.
  int get length => _root?.size ?? 0;

  /// The value for [key], or `null` when it is absent.
  V? get(K key) {
    var node = _root;
    while (node != null) {
      final order = _compare(key, node.key);
      if (order == 0) {
        return node.value;
      }
      node = order < 0 ? node.left : node.right;
    }
    return null;
  }

  /// A copy with [key] mapped to [value], replacing any earlier value.
  Table<K, V> put(K key, V value) {
    int order(_Node<K, V> node) => _compare(key, node.key);
    return Table._(
      _compare,
      sought(_root, order) == null
          ? placed(
              _root,
              _Node(key, value, priorities.priority(), null, null),
              order,
            )
          : replaced(
              _root,
              order,
              (node) => _Node(key, value, node.priority, node.left, node.right),
            ),
    );
  }

  /// A copy with [keys], some, in ascending order, mapped to [values]. No key
  /// of this table is among them or between them, so they go in together,
  /// as one tree built in one pass.
  Table<K, V> run(List<K> keys, List<V> values) {
    final ranks = [for (final _ in keys) priorities.priority()];
    final (low, high) = split(_root, (node) => _compare(keys.first, node.key));
    final built = assembled<_Node<K, V>>(
      ranks,
      (index, _, left, right) =>
          _Node(keys[index], values[index], ranks[index], left, right),
    );
    return Table._(_compare, join(join(low, built), high));
  }

  /// The value for the greatest key below [key], or `null` for none.
  V? before(K key) {
    V? found;
    var node = _root;
    while (node != null) {
      if (_compare(node.key, key) < 0) {
        found = node.value;
        node = node.right;
      } else {
        node = node.left;
      }
    }
    return found;
  }

  /// Every entry, in key order.
  List<(K, V)> get entries {
    final found = <(K, V)>[];
    visit(_root, (node) => found.add((node.key, node.value)));
    return found;
  }
}

final class _Node<K, V> extends Node<_Node<K, V>> {
  _Node(this.key, this.value, this.priority, this.left, this.right)
    : size = 1 + (left?.size ?? 0) + (right?.size ?? 0);

  final K key;
  final V value;
  @override
  final int priority;
  @override
  final _Node<K, V>? left;
  @override
  final _Node<K, V>? right;
  final int size;

  @override
  _Node<K, V> make(_Node<K, V>? left, _Node<K, V>? right) =>
      _Node(key, value, priority, left, right);
}
