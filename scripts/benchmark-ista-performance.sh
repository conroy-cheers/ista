#!/usr/bin/env bash
set -euo pipefail

: "${ISTA_CORE_DIAGNOSTICS_TEST:?ISTA_CORE_DIAGNOSTICS_TEST must name the packaged regression runner}"
: "${ISTA_OPTIMIZED_EXECUTABLE:?ISTA_OPTIMIZED_EXECUTABLE must name the optimized direct-ENET launcher}"
: "${ISTA_UNOPTIMIZED_EXECUTABLE:?ISTA_UNOPTIMIZED_EXECUTABLE must name the unoptimized direct-ENET launcher}"

artifact_root="${1:-$PWD/artifacts/performance-$(date +%Y%m%d-%H%M%S)}"

mkdir -p "$artifact_root"

run_case() {
  local name="$1"
  local family="$2"
  local executable="$3"
  local shared_state="$artifact_root/$family-state"
  local shared_cache="$artifact_root/$family-cache"
  shift 3
  if [ -s "$artifact_root/$name/metrics.json" ]; then
    echo "Reusing completed benchmark case: $name"
    return 0
  fi
  mkdir -p "$shared_state" "$shared_cache"
  env \
    ISTA_TEST_STATE_HOME="$shared_state" \
    ISTA_TEST_CACHE_HOME="$shared_cache" \
    ISTA_DIRECT_ENET_EXECUTABLE="$executable" \
    "$@" \
    "$ISTA_CORE_DIAGNOSTICS_TEST" "$artifact_root/$name"
}

# Each cold run creates its family's persistent Wine/ISTA/WebView state; the
# corresponding warm run reuses it. The final case isolates Chromium's
# conservative first-run flag while retaining the optimized caches.
run_case unoptimized-cold unoptimized "$ISTA_UNOPTIMIZED_EXECUTABLE"
run_case unoptimized-warm unoptimized "$ISTA_UNOPTIMIZED_EXECUTABLE"
run_case optimized-cold optimized "$ISTA_OPTIMIZED_EXECUTABLE"
run_case optimized-warm optimized "$ISTA_OPTIMIZED_EXECUTABLE"
run_case optimized-warm-no-first-run optimized "$ISTA_OPTIMIZED_EXECUTABLE" \
  WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS=--no-first-run

jq -n \
  --slurpfile unoptimizedCold "$artifact_root/unoptimized-cold/metrics.json" \
  --slurpfile unoptimizedWarm "$artifact_root/unoptimized-warm/metrics.json" \
  --slurpfile optimizedCold "$artifact_root/optimized-cold/metrics.json" \
  --slurpfile optimizedWarm "$artifact_root/optimized-warm/metrics.json" \
  --slurpfile noFirstRun "$artifact_root/optimized-warm-no-first-run/metrics.json" \
  '{schema:"ista-performance-comparison-v1", cases:[{name:"unoptimized-cold", metrics:$unoptimizedCold[0]}, {name:"unoptimized-warm", metrics:$unoptimizedWarm[0]}, {name:"optimized-cold", metrics:$optimizedCold[0]}, {name:"optimized-warm", metrics:$optimizedWarm[0]}, {name:"optimized-warm-no-first-run", metrics:$noFirstRun[0]}]}' \
  > "$artifact_root/comparison.json"

jq . "$artifact_root/comparison.json"
