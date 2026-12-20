#!/bin/sh
while [ $# -gt 0 ]; do
  if [ "$1" = "--out" ]; then OUT="$2"; fi
  shift
done
cp -R "$(dirname "$0")/../golden/." "$OUT"
