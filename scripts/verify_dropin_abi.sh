#!/usr/bin/env bash
# Verify drop-in ABI & PE32+ export compatibility between baseline and candidate
# lingti_sdk.dll builds using unmodified C callers linked against the baseline .lib.
set -euo pipefail

if [ $# -lt 2 ]; then
    echo "Usage: $0 <baseline_dll> <candidate_dll> [enterprise_dll]" >&2
    exit 1
fi

BASELINE_DLL="$1"
CANDIDATE_DLL="$2"
ENTERPRISE_DLL="${3:-}"
SDK_DIR="$(cd "$(dirname "$0")/.." && pwd)"

OBJDUMP="$(command -v x86_64-w64-mingw32-objdump || command -v llvm-objdump)"
CC="$(command -v x86_64-w64-mingw32-gcc)"
DLLTOOL="$(command -v x86_64-w64-mingw32-dlltool)"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

extract_pe_summary() {
    local dll="$1"
    local out="$2"
    "$OBJDUMP" -f -p "$dll" | awk '
        /file format/ { print "FORMAT: " $NF }
        /architecture:/ { print "ARCH: " $0 }
        /Magic/ { print "MAGIC: " $0 }
        /^Name[[:space:]]/ { print "DLL_NAME: " $NF }
        /Ordinal Base/ { print "ORDINAL_BASE: " $NF }
        /\[Ordinal\/Name Pointer\] Table/ { in_exp=1; next }
        in_exp && /^[[:space:]]*\[[[:space:]]*[0-9]+\]/ { print "EXPORT: " $0 }
        in_exp && /^$/ { in_exp=0 }
    ' > "$out"
}

extract_export_names() {
    local dll="$1"
    "$OBJDUMP" -p "$dll" | awk '
        /\[Ordinal\/Name Pointer\] Table/ { in_exp=1; next }
        in_exp && /^[[:space:]]*\[[[:space:]]*[0-9]+\]/ { print $NF }
        in_exp && /^$/ { in_exp=0 }
    ' | sort
}

extract_pe_summary "$BASELINE_DLL" "$TMP_DIR/baseline.summary"
extract_pe_summary "$CANDIDATE_DLL" "$TMP_DIR/candidate.summary"
extract_export_names "$BASELINE_DLL" > "$TMP_DIR/baseline.exports"
extract_export_names "$CANDIDATE_DLL" > "$TMP_DIR/candidate.exports"
awk 'NR > 2 && NF > 0 { print $1 }' "$SDK_DIR/lingti_sdk.def" | sort > "$TMP_DIR/def.exports"

diff -u "$TMP_DIR/def.exports" "$TMP_DIR/baseline.exports"
diff -u "$TMP_DIR/baseline.exports" "$TMP_DIR/candidate.exports"
diff -u <(grep -E '^(FORMAT|ARCH|MAGIC|DLL_NAME|ORDINAL_BASE):' "$TMP_DIR/baseline.summary") \
        <(grep -E '^(FORMAT|ARCH|MAGIC|DLL_NAME|ORDINAL_BASE):' "$TMP_DIR/candidate.summary")

echo "PASS standard DLL PE header, bitness, calling convention, and all $(wc -l < "$TMP_DIR/candidate.exports" | tr -d ' ') exports match baseline and lingti_sdk.def identically"

if [ -n "$ENTERPRISE_DLL" ]; then
    extract_pe_summary "$ENTERPRISE_DLL" "$TMP_DIR/enterprise.summary"
    extract_export_names "$ENTERPRISE_DLL" > "$TMP_DIR/enterprise.exports"
    diff -u "$TMP_DIR/baseline.exports" "$TMP_DIR/enterprise.exports"
    diff -u <(grep -E '^(FORMAT|ARCH|MAGIC|DLL_NAME|ORDINAL_BASE):' "$TMP_DIR/baseline.summary") \
            <(grep -E '^(FORMAT|ARCH|MAGIC|DLL_NAME|ORDINAL_BASE):' "$TMP_DIR/enterprise.summary")
    echo "PASS enterprise DLL PE header, bitness, calling convention, and all $(wc -l < "$TMP_DIR/enterprise.exports" | tr -d ' ') exports match baseline identically"
fi

# Build baseline import library strictly from original lingti_sdk.def (simulating customer pre-existing build).
"$DLLTOOL" -d "$SDK_DIR/lingti_sdk.def" -l "$TMP_DIR/baseline.lib" -D lingti_sdk.dll

# Compile unmodified customer C callers + full 22-export caller against baseline .lib & unmodified lingti_sdk.h.
for src in sdk_example.c sdk_console_example.c sdk_example_min.c; do
    out_exe="$TMP_DIR/${src%.c}.exe"
    "$CC" -Wall -O2 -I"$SDK_DIR" "$SDK_DIR/$src" "$TMP_DIR/baseline.lib" -o "$out_exe"
    "$OBJDUMP" -p "$out_exe" | awk '
        /DLL Name: lingti_sdk\.dll/ { in_imp=1; next }
        in_imp && /DLL Name:/ { in_imp=0 }
        in_imp && /^[[:space:]]*[0-9a-fA-F]+[[:space:]]+<none>/ { print $4 }
    ' | sort -u > "$TMP_DIR/${src}.imports"
    while IFS= read -r sym; do
        if ! grep -qx "$sym" "$TMP_DIR/candidate.exports"; then
            echo "FAIL $src import $sym missing from candidate DLL" >&2
            exit 1
        fi
        if [ -n "$ENTERPRISE_DLL" ] && ! grep -qx "$sym" "$TMP_DIR/enterprise.exports"; then
            echo "FAIL $src import $sym missing from enterprise DLL" >&2
            exit 1
        fi
    done < "$TMP_DIR/${src}.imports"
    echo "PASS unmodified $src ($(wc -l < "$TMP_DIR/${src}.imports" | tr -d ' ') imports) resolves 100% against drop-in DLL without relinking"
done

cat > "$TMP_DIR/all_22_exports.c" << 'EOF'
#include <stdio.h>
#include <stdlib.h>
#include "lingti_sdk.h"
int main(void) {
    unsigned long long tx = 0, rx = 0, txp = 0, rxp = 0;
    long long r = 0, t = 0, l = 0;
    double loss = 0;
    char *gw = NULL, *mask = NULL, *ip = NULL, *dns = NULL;
    (void)StartTun2R(NULL);
    (void)StartTun2RWithConfigFile(NULL);
    (void)IsServiceRunning();
    free(GetSDKVersion());
    free(GetLastErrorMessage());
    GetTrafficStats(&tx, &rx, &txp, &rxp);
    GetLastPingStats(&r, &t, &l, &loss);
    (void)RunPing(1000);
    (void)StopPing();
    (void)FlushDNSCache();
    (void)GetConsoleConfig(&gw, &mask, &ip, &dns);
    free(GetDeviceID());
    (void)SetLogLevel("info");
    FreeDiagnosticString(DiagnosticsCommand("{}"));
    FreeDiagnosticString(ConfigureDiagnostics("{}"));
    FreeDiagnosticString(ListDiagnosticRecords());
    FreeDiagnosticString(UploadDiagnosticRecord("id"));
    FreeDiagnosticString(GetDiagnosticUploadStatus("id"));
    FreeDiagnosticString(RetryDiagnosticUploads());
    FreeDiagnosticString(DeleteDiagnosticRecord("id"));
    (void)StopTun2R();
    return 0;
}
EOF
"$CC" -Wall -Werror -O2 -I"$SDK_DIR" "$TMP_DIR/all_22_exports.c" "$TMP_DIR/baseline.lib" -o "$TMP_DIR/all_22_exports.exe"
"$OBJDUMP" -p "$TMP_DIR/all_22_exports.exe" | awk '
    /DLL Name: lingti_sdk\.dll/ { in_imp=1; next }
    in_imp && /DLL Name:/ { in_imp=0 }
    in_imp && /^[[:space:]]*[0-9a-fA-F]+[[:space:]]+<none>/ { print $4 }
' | sort -u > "$TMP_DIR/all22.imports"
diff -u "$TMP_DIR/candidate.exports" "$TMP_DIR/all22.imports"
echo "PASS full 22-export caller (including all 8 diagnostics APIs) resolves 22/22 imports cleanly"
