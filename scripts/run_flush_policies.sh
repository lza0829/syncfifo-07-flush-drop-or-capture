#!/bin/sh
# Run both opposing flush faces on the SAME fixture and require both banners.
set -e
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
sh "$ROOT/scripts/run_flush_policy.sh" drop
sh "$ROOT/scripts/run_flush_policy.sh" capture
echo "FLUSH_BOTH_POLICIES_PASS"
