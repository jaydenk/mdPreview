#!/usr/bin/env bash
# Says how version A stands against version B, numerically by component (0.10.0 is newer than 0.9.0): prints newer,
# same or older. Both must be X.Y.Z. Used by the tap workflow so a release published late cannot put the tap back to an
# older version. Usage: Scripts/version-compare.sh <A> <B>
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "usage: version-compare.sh <A> <B>" >&2
  exit 2
fi
for each in "$1" "$2"; do
  [[ "$each" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "error: '$each' is not a version like 0.1.0" >&2; exit 1; }
done
IFS=. read -r a1 a2 a3 <<<"$1"
IFS=. read -r b1 b2 b3 <<<"$2"
# 10# keeps a component such as 08 from being read as octal.
for pair in "$a1 $b1" "$a2 $b2" "$a3 $b3"; do
  read -r x y <<<"$pair"
  if ((10#$x > 10#$y)); then echo newer; exit 0; fi
  if ((10#$x < 10#$y)); then echo older; exit 0; fi
done
echo same
