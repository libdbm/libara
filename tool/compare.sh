#!/usr/bin/env bash
# Times this working copy against another copy of libara, with
# benchmark/main.dart compiled ahead of time from each, run in turn so that
# what else the machine does falls on both alike. The other copy is given
# this one's benchmark/main.dart, so make it a copy nothing else uses.
#
# usage: tool/compare.sh <other copy> <rounds> [name...]
#
# Prints each operation's best time in both and their ratio, and the
# geometric mean of each set.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
other="$1"
rounds="$2"
shift 2
work="$(mktemp -d "${TMPDIR:-/tmp}/libara-compare.XXXXXX")"
trap 'rm -rf "$work"' EXIT

mkdir -p "$other/benchmark"
cmp -s "$here/benchmark/main.dart" "$other/benchmark/main.dart" ||
  cp "$here/benchmark/main.dart" "$other/benchmark/main.dart"
(cd "$other" && dart compile exe benchmark/main.dart -o "$work/before" >/dev/null) &
(cd "$here" && dart compile exe benchmark/main.dart -o "$work/after" >/dev/null) &
wait

echo "load before: $(uptime | sed 's/.*averages*: //')"
for ((round = 0; round < rounds; round++)); do
  "$work/before" "$@" >>"$work/before.txt"
  "$work/after" "$@" >>"$work/after.txt"
done
echo "load after: $(uptime | sed 's/.*averages*: //')"
awk -F'\t' '
  NR == FNR { if (!($1 in a) || $2 < a[$1]) a[$1] = $2; next }
  { if (!($1 in b)) order[++n] = $1; if (!($1 in b) || $2 < b[$1]) b[$1] = $2 }
  END {
    printf "%-34s %12s %12s %7s\n", "operation, us", "before", "after", "ratio"
    for (i = 1; i <= n; i++) {
      name = order[i]
      ratio = b[name] / a[name]
      printf "%-34s %12.2f %12.2f %7.2f\n", name, a[name], b[name], ratio
      set = substr(name, 1, 1)
      sum[set] += log(ratio)
      count[set]++
    }
    for (set in sum) printf "set %s: geometric mean %.2f\n", set, exp(sum[set] / count[set])
  }
' "$work/before.txt" "$work/after.txt"
