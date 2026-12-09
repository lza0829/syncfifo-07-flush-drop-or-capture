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

iverilog -g2012 -I rtl -o "$OUT/tb_level_marks.vvp" \
  rtl/fifo_mem.v rtl/fifo_ptr.v rtl/fifo_flags.v rtl/fifo_capture.v rtl/sync_fifo.v \
  tb/tb_level_marks.v
vvp "$OUT/tb_level_marks.vvp" | tee "$OUT/marks.log"
grep -q "MARKS_PASS" "$OUT/marks.log"
