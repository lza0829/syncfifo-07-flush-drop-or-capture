#!/bin/sh
set -e
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/data/runs"
mkdir -p "$OUT"
cd "$ROOT"

# User-local EDA prefix fallback (no-op in the Docker image with system tools).
. "$ROOT/scripts/toolenv.sh"

command -v iverilog >/dev/null 2>&1 || { echo "FATAL: iverilog not found in PATH"; exit 127; }
command -v vvp >/dev/null 2>&1 || { echo "FATAL: vvp not found in PATH"; exit 127; }

RTL="rtl/fifo_mem.v rtl/fifo_ptr.v rtl/fifo_flags.v rtl/fifo_capture.v rtl/sync_fifo.v"

iverilog -g2012 -I rtl -o "$OUT/tb_sync_fifo.vvp" \
  $RTL tb/tb_sync_fifo.v
vvp "$OUT/tb_sync_fifo.vvp" | tee "$OUT/sim.log"
grep -q "TB_PASS" "$OUT/sim.log"

iverilog -g2012 -I rtl -o "$OUT/tb_level_marks.vvp" \
  $RTL tb/tb_level_marks.v
vvp "$OUT/tb_level_marks.vvp" | tee "$OUT/marks.log"
grep -q "MARKS_PASS" "$OUT/marks.log"

# Flush dual-policy fixture: same A/B fixture, drop vs capture faces.
# The flush edges are pinned into the wave gate; canonical artifacts land in
# flush_drop.log/.account and flush_capture.log/.account.
sh "$ROOT/scripts/run_flush_policies.sh" > "$OUT/flush_policies.log" 2>&1
grep -q "FLUSH_BOTH_POLICIES_PASS" "$OUT/flush_policies.log"
echo "FLUSH_WAVE_PIN fixture=flush_isolation_v1 drop_edges=$(grep -c 'FLUSH_EDGE' "$OUT/flush_drop.log") capture_edges=$(grep -c 'FLUSH_EDGE' "$OUT/flush_capture.log")" \
  | tee -a "$OUT/sim.log"

echo "SIM_SUITE_PASS" | tee -a "$OUT/sim.log"
