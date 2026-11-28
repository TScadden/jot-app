#!/bin/bash
# Workout sync ROUND 4 — runs the kotlinc harness for the pure
# native bucketer computeEnrichmentFromRecords.
#
# Extracts the BEGIN/END PURE ENRICHMENT block verbatim from
# HealthConnectBridgePlugin.kt, compiles it with
# EnrichmentHarness.kt against the Kotlin stdlib only (the
# package's kotlinc-check pattern: standalone kotlinc, no
# Gradle), and runs the fixture assertions.
#
# Env: KOTLINC (default: kotlinc on PATH), JAVA (default: java
# on PATH), TMPDIR (build dir lives under it; set a per-worker
# TMPDIR on workspace disk — never the /tmp tmpfs).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PLUGIN="$HERE/../android/src/main/kotlin/com/notel/notel/playground/flutter/health_connect_bridge/HealthConnectBridgePlugin.kt"
KOTLINC="${KOTLINC:-kotlinc}"
JAVA="${JAVA:-java}"
BUILD="${TMPDIR:-/tmp}/enrichment-harness-build"
mkdir -p "$BUILD"

# The block's one stdlib import (kotlin.math.roundToInt) lives
# at the plugin file's top, outside the extraction markers —
# prepend it so the extracted file compiles standalone.
echo "import kotlin.math.roundToInt" > "$BUILD/PureEnrichment.kt"
awk '/\/\/ BEGIN PURE ENRICHMENT/,/\/\/ END PURE ENRICHMENT/' \
  "$PLUGIN" >> "$BUILD/PureEnrichment.kt"
grep -q "fun computeEnrichmentFromRecords" "$BUILD/PureEnrichment.kt"

"$KOTLINC" "$BUILD/PureEnrichment.kt" "$HERE/EnrichmentHarness.kt" \
  -include-runtime -d "$BUILD/harness.jar"
"$JAVA" -jar "$BUILD/harness.jar"
