#!/usr/bin/env bash
# Runs every test. Fakes stand in for Claude and the system tools.
cd "$(dirname "$0")/scripts" || exit 1
failed=0
for t in */test-*.sh; do
  echo "== $t"
  bash "$t" || failed=1
done
for t in */*.test.js; do
  echo "== $t"
  node --test "$t" || failed=1
done
[ "$failed" -eq 0 ] && echo "All tests passed." || echo "Some tests FAILED."
exit "$failed"
