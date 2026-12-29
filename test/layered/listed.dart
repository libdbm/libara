import 'package:libara/src/layered/layered.dart';
import 'package:libara/src/attributed/attributed.dart';
import 'package:libara/src/persistent/command.dart';
import 'package:libara/src/range/range.dart';
import 'package:libara/src/sequence/sequence.dart';

/// A grammar whose layers are what [list] gives for the whole of the layer
/// below, over the region [reach] gives, for tests that need ranges no
/// markup makes.
final class Listed implements Grammar<int> {
  const Listed(this.depth, this.list, this.reach, {this.crosses = _clamp});

  @override
  final int depth;

  final List<ARange> Function(Layered<int> document, int layer) list;

  final Range Function(Layered<int> document, int layer, Range changed) reach;

  final Crossing Function() crosses;

  static Crossing _clamp() => Crossing.clamp;

  @override
  Derived derive(Layered<int> document, int layer, Range region) => (
    ranges: [
      for (final range in list(document, layer))
        if (range.within(region)) range,
    ],
    diagnostics: const [],
  );

  @override
  Range affected(Layered<int> document, int layer, Range changed) =>
      reach(document, layer, changed);

  @override
  Result<Derivation<int>> edit(Layered<int> document, Edit<int> change) =>
      const Failure(Kind.invalid, 'no structural edits');

  @override
  Result<Change<int>> valid(Layered<int> document, Edit<int> change) =>
      kept(document, change);

  @override
  List<int> escaped(List<int> text, {bool raw = false}) => text;

  @override
  Crossing crossing(Layered<int> document, int layer, ARange range) =>
      crosses();
}
