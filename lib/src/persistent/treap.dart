import 'dart:typed_data';

import '../sequence/sequence.dart';

/// A node of a persistent treap: a priority and two children.
///
/// Each tree extends this with what its nodes store. The endpoint tree
/// stores positions relative to its parents', so it has its own edits, each
/// carrying positions down; the others share those here.
abstract base class Node<N extends Node<N>> {
  /// For subclasses.
  const Node();

  /// The heap order: no node has a higher priority than its parent.
  int get priority;

  /// The left child.
  N? get left;

  /// The right child.
  N? get right;

  /// This node over the children [left] and [right].
  N make(N? left, N? right);
}

/// A tree of as many nodes as [priorities], in their order, each with its
/// priority there, made by [make] once, after its children: [make] is
/// given a node's index, the index of its parent, or -1 for the root, and
/// its children as made. Linear in the number of nodes.
///
/// The tree is the one joining them one by one gives: a node keeps every
/// earlier node of no higher priority below it on its left, as [join] puts
/// the right tree on top where the priorities tie. Its shape is worked out
/// first, from the priorities alone, so no node is made and then made
/// again over its children.
N? assembled<N extends Node<N>>(
  List<int> priorities,
  N Function(int index, int parent, N? left, N? right) make,
) {
  final count = priorities.length;
  if (count == 0) {
    return null;
  }
  final lefts = Int32List(count)..fillRange(0, count, -1);
  final rights = Int32List(count)..fillRange(0, count, -1);
  // The right spine still open, as indices.
  final spine = Int32List(count);
  var top = 0;
  for (var index = 0; index < count; index++) {
    var below = -1;
    while (top > 0 && priorities[spine[top - 1]] <= priorities[index]) {
      below = spine[--top];
    }
    lefts[index] = below;
    if (top > 0) {
      rights[spine[top - 1]] = index;
    }
    spine[top++] = index;
  }
  N? made(int index, int parent) => index < 0
      ? null
      : make(
          index,
          parent,
          made(lefts[index], index),
          made(rights[index], index),
        );
  return made(spine[0], -1);
}

/// The trees [left] and [right] joined into one, every node of [left]
/// first.
N? join<N extends Node<N>>(N? left, N? right) {
  if (left == null) {
    return right;
  }
  if (right == null) {
    return left;
  }
  return left.priority > right.priority
      ? left.make(left.left, join(left.right, right))
      : right.make(join(left, right.left), right.right);
}

/// [node] split into the nodes where [order], which never increases over
/// the tree's order, is positive, and the rest.
(N?, N?) split<N extends Node<N>>(N? node, int Function(N node) order) {
  if (node == null) {
    return (null, null);
  }
  if (order(node) > 0) {
    final (low, high) = split(node.right, order);
    return (node.make(node.left, low), high);
  }
  final (low, high) = split(node.left, order);
  return (low, node.make(high, node.right));
}

/// The node of [root] where [order] is zero, or `null`: [order] says of a
/// node whether what is sought comes after it, is it, or comes before it, by
/// a positive number, zero, or a negative one.
N? sought<N extends Node<N>>(N? root, int Function(N node) order) {
  var node = root;
  while (node != null) {
    final by = order(node);
    if (by == 0) {
      return node;
    }
    node = by < 0 ? node.left : node.right;
  }
  return null;
}

/// [root] with [leaf], which has no children, where [order], as for
/// [sought], puts it; no node is there already.
///
/// One descent: the leaf goes above the first node of no higher priority,
/// and only that node's subtree is split.
N placed<N extends Node<N>>(N? root, N leaf, int Function(N node) order) {
  if (root == null) {
    return leaf;
  }
  if (root.priority <= leaf.priority) {
    final (low, high) = split(root, order);
    return leaf.make(low, high);
  }
  return order(root) < 0
      ? root.make(placed(root.left, leaf, order), root.right)
      : root.make(root.left, placed(root.right, leaf, order));
}

/// [root] with [change] made of the node [order] finds, as [sought] does,
/// which must be there: the tree to put in its place.
N? replaced<N extends Node<N>>(
  N? root,
  int Function(N node) order,
  N? Function(N node) change,
) {
  final by = order(root!);
  return by == 0
      ? change(root)
      : by < 0
      ? root.make(replaced(root.left, order, change), root.right)
      : root.make(root.left, replaced(root.right, order, change));
}

/// Nothing, or a [Kind.invalid] failure, naming the tree [name], for the
/// first node below [root] with a higher priority than its parent.
Result<void> heap<N extends Node<N>>(N? root, String name) =>
    _heap(root, null, name);

Result<void> _heap<N extends Node<N>>(N? node, int? limit, String name) {
  if (node == null) {
    return const Success(null);
  }
  if (limit != null && node.priority > limit) {
    return Failure(Kind.invalid, '$name: heap order broken');
  }
  return _heap(
    node.left,
    node.priority,
    name,
  ).flatMap((_) => _heap(node.right, node.priority, name));
}

/// [each] called with every node below [root], in tree order.
void visit<N extends Node<N>>(N? root, void Function(N node) each) {
  if (root != null) {
    visit(root.left, each);
    each(root);
    visit(root.right, each);
  }
}
