#!/usr/bin/env bash
# Sample RadiantWave performance inside the test VM.
# Usage: vm-benchmark.sh [duration_seconds] [output_file]
# Compare Cage/Wayland vs DRM/KMS by switching backend, rebooting, and running
# the same scroller workload for the same duration.
set -u

DURATION="${1:-60}"
OUT="${2:-/tmp/rw-benchmark-$(date +%s).txt}"
METRICS="${RADIANTWAVE_METRICS_FILE:-/home/kiosk/radiantwave-metrics.csv}"
LOG="${HOME:-/home/kiosk}/.local/radiantwave/log.txt"
CLK_TCK=$(getconf CLK_TCK 2>/dev/null || echo 100)

PID=$(pgrep -f '\.radiantwave-unwrapped' | head -n1 || true)
if [ -z "$PID" ]; then
  PID=$(pgrep -x radiantwave | head -n1 || true)
fi

sample_proc_ticks() {
  [ -r "/proc/$1/stat" ] || { echo 0; return; }
  awk '{print $14+$15}' "/proc/$1/stat"
}

sample_rss_kb() {
  [ -r "/proc/$1/status" ] || { echo 0; return; }
  awk '/^VmRSS:/ {print $2}' "/proc/$1/status"
}

sample_sys_cpu() {
  awk '/^cpu / {print $2+$3+$4+$5+$6+$7+$8, $5+$6}' /proc/stat
}

{
  echo "timestamp=$(date -Is)"
  echo "duration_s=$DURATION"
  echo "app_pid=${PID:-none}"
  echo "app_cmd=$(tr '\0' ' ' < /proc/${PID:-0}/cmdline 2>/dev/null || true)"
  echo "video_driver=$(grep 'SDL video driver' "$LOG" 2>/dev/null | tail -n1)"
  echo "cage_processes=$(pgrep -c cage 2>/dev/null || true)"
  echo "seatd_processes=$(pgrep -c seatd 2>/dev/null || true)"
  if [ -z "$PID" ]; then
    echo "error=radiantwave not running"
    exit 1
  fi

  start_row=1
  [ -r "$METRICS" ] && start_row=$(($(wc -l < "$METRICS") + 1))
  p0=$(sample_proc_ticks "$PID")
  read -r s0 i0 < <(sample_sys_cpu)
  rss_sum=0; rss_count=0; rss_max=0
  end=$((SECONDS + DURATION))
  while [ "$SECONDS" -lt "$end" ]; do
    r=$(sample_rss_kb "$PID")
    rss_sum=$((rss_sum + r)); rss_count=$((rss_count + 1))
    [ "$r" -gt "$rss_max" ] && rss_max=$r
    sleep 1
  done
  p1=$(sample_proc_ticks "$PID")
  read -r s1 i1 < <(sample_sys_cpu)
  elapsed=$DURATION

  proc_cpu=$(awk -v d=$((p1 - p0)) -v hz="$CLK_TCK" -v e="$elapsed" 'BEGIN{printf "%.1f", (d/hz)/e*100}')
  sys_total=$((s1 - s0))
  sys_idle=$((i1 - i0))
  sys_busy=0
  [ "$sys_total" -gt 0 ] && sys_busy=$((100 * (sys_total - sys_idle) / sys_total))
  avg_rss=0
  [ "$rss_count" -gt 0 ] && avg_rss=$((rss_sum / rss_count))

  echo "process_cpu_percent=$proc_cpu"
  echo "system_cpu_busy_percent=$sys_busy"
  echo "rss_avg_kb=$avg_rss"
  echo "rss_max_kb=$rss_max"

  if [ -r "$METRICS" ]; then
    echo "--- frame metrics summary ---"
    awk -F, -v start="$start_row" '
      NR<start {next}
      {
        rows++; fps+=$3; frame+=$4; p95+=$5; slow+=$10
        if ($6 > maxf) maxf=$6
        if ($8 > avgpres) avgpres=$8
        if ($9 > maxpres) maxpres=$9
        if ($3 < minfps || rows==1) minfps=$3
        if ($3 > maxfps || rows==1) maxfps=$3
      }
      END {
        if (rows>0) {
          printf "rows=%d\navg_fps=%.2f\nmin_fps=%.2f\nmax_fps=%.2f\navg_frame_ms=%.3f\navg_p95_ms=%.3f\nmax_frame_ms=%.3f\navg_present_ms=%.3f\nmax_present_ms=%.3f\nslow_frames_total=%d\n", rows, fps/rows, minfps, maxfps, frame/rows, p95/rows, maxf, avgpres/rows, maxpres, slow
        } else {
          print "no_metric_rows=1"
        }
      }
    ' "$METRICS"
  else
    echo "frame_metrics=missing:$METRICS"
  fi
} | tee "$OUT"
