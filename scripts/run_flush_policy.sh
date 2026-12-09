#!/bin/sh
# Run ONE flush policy face on the shared A/B fixture.
#   usage: run_flush_policy.sh drop|capture
# Builds the same tb/tb_flush_fixture.v with the face macro, runs it, tees the
# log to data/runs/flush_<face>.log and the account to data/runs/flush_<face>.account.
set -e

KIND="$1"
case "$KIND" in
  drop|capture) ;;
  *) echo "usage: $0 drop|capture" >&2; exit 2 ;;
esac
UPPER="$(printf '%s' "$KIND" | tr 'a-z' 'A-Z')"

ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/data/runs"
mkdir -p "$OUT"
cd "$ROOT"

# User-local EDA prefix fallback (no-op in the Docker image with system tools).
. "$ROOT/scripts/toolenv.sh"

command -v iverilog >/dev/null 2>&1 || { echo "FATAL: iverilog not found in PATH"; exit 127; }
command -v vvp >/dev/null 2>&1 || { echo "FATAL: vvp not found in PATH"; exit 127; }

RTL="rtl/fifo_mem.v rtl/fifo_ptr.v rtl/fifo_flags.v rtl/fifo_capture.v rtl/sync_fifo.v"
LOG="$OUT/flush_${KIND}.log"
ACCOUNT="$OUT/flush_${KIND}.account"
VCD="$OUT/flush_${KIND}.vcd"
VVP="$OUT/tb_flush_${KIND}.vvp"

# The TB writes fixed names; move them to the face-specific artifacts.
rm -f "$OUT/flush_account.out" "$OUT/flush_fixture.vcd" "$LOG" "$ACCOUNT" "$VCD" "$VVP"

iverilog -g2012 -I rtl "-DPOLICY_${UPPER}" -o "$VVP" \
  $RTL tb/tb_flush_fixture.v

vvp "$VVP" 2>&1 | tee "$LOG"

# Canonical account artifact (the TB always writes the fixed account path).
if [ -f "$OUT/flush_account.out" ]; then
  mv -f "$OUT/flush_account.out" "$ACCOUNT"
fi
if [ -f "$OUT/flush_fixture.vcd" ]; then
  mv -f "$OUT/flush_fixture.vcd" "$VCD"
fi

grep -q "FLUSH_${UPPER}_PASS" "$LOG"
echo "FLUSH_POLICY_PASS ${KIND}" | tee -a "$LOG"
