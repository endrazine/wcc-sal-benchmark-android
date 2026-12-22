#!/bin/sh
#
# mk_sal_bench_android.sh -- SAL benchmark driver for Android/Bionic over adb.
#
# Runs the same wsh testfunc() fault-injection corpus as mk_sal_bench.sh, but
# the wsh invocations execute ON the Android device (via `adb shell`) while the
# orchestration (loop, metadata, summary, collection) runs here on the host.
# wsh appends TAG/SIG to ./learnwitch.log in its cwd, so we run every function
# from $DEVDIR and the device-side learnwitch.log accumulates across the corpus;
# we pull it back into $OUTDIR, which aggregate.py then scores unchanged.
#
# Prereqs:
#   - adb on PATH, device authorised (`adb devices` shows it).
#   - wsh + scripts/ already deployed on the device (deploy.sh from
#     wcc-install-android-bin), at $DEVDIR below.
#
# Usage:
#   ./mk_sal_bench_android.sh
#   SEED=1234 ITER=80 WSH_TIMEOUT=10 TOTAL_HOURS=1 BOARD=galaxy-s9 ./mk_sal_bench_android.sh
#   LOADBIN=1 ./mk_sal_bench_android.sh      # retry WITH loadbin if recall is thin
#   SERIAL=<adb-serial> ./mk_sal_bench_android.sh   # pick a device if several attached
#
set -eu

# ---- config ----------------------------------------------------------
SERIAL=${SERIAL:-}
ADB="adb"; [ -n "$SERIAL" ] && ADB="adb -s $SERIAL"
DEVDIR=${DEVDIR:-/data/local/tmp/wsh-test}
SEED=${SEED:-1234}
ITER=${ITER:-80}
WSH_TIMEOUT=${WSH_TIMEOUT:-10}
TOTAL_HOURS=${TOTAL_HOURS:-1}
OUTDIR=${OUTDIR:-./results/galaxy-s9}
BOARD=${BOARD:-galaxy-s9}
# Bionic on Android 10+ lives in the apex; the interactive probe confirmed this
# exact path. Override LIBC_PATH for Android 8/9 (/system/lib64/libc.so).
LIBC_PATH=${LIBC_PATH:-/apex/com.android.runtime/lib64/bionic/libc.so}
FSIZE_BLOCKS=${FSIZE_BLOCKS:-16384}
LOGCAP_BYTES=${LOGCAP_BYTES:-262144}

# loadbin: OFF by default. The interactive probe tagged Bionic memcpy read/write
# with NO loadbin, i.e. the process libc is directly reflected and callable
# (same class as x86/sparc glibc). Set LOADBIN=1 to prepend loadbin("$LIBC_PATH")
# if a no-loadbin run comes back with poor recall.
if [ "${LOADBIN:-0}" = "1" ]; then
	LOADBIN_STMT="loadbin(\"$LIBC_PATH\"); "
else
	LOADBIN_STMT=""
fi

# Same hardcoded corpus as mk_sal_bench.sh, so the numbers compare directly.
CORPUS="atof atoi atol bcmp index rindex \
memchr memcmp memcpy memmove memset \
strcat strchr strcmp strcoll strcpy strcspn strdup strlen \
strncat strncmp strncpy strnlen strpbrk strrchr strspn strstr \
strtod strtok strtol strtoul strxfrm"
NFUNCS=$(echo $CORPUS | wc -w | tr -d ' ')
PERFUNC_CAP=$(( TOTAL_HOURS * 3600 / NFUNCS ))

log(){ echo "== $*"; }
dev(){ $ADB shell "$1"; }                 # run a command on the device
devq(){ $ADB shell "$1" 2>/dev/null | tr -d '\r'; }   # ...and clean CRLF for capture

# ---- sanity --------------------------------------------------------------
command -v adb >/dev/null 2>&1 || { echo "!! adb not on PATH" >&2; exit 1; }
$ADB get-state >/dev/null 2>&1 || { echo "!! no adb device (check: adb devices)" >&2; exit 1; }
dev "[ -x $DEVDIR/wsh ]" || { echo "!! $DEVDIR/wsh not found on device -- run deploy.sh first" >&2; exit 1; }

# Does the device shell have timeout(1)? (toybox usually does.) If not, rely on
# WSH_TIMEOUT alone to bound each call.
if devq "command -v timeout" | grep -q .; then
	TOPFX="timeout $PERFUNC_CAP "
else
	TOPFX=""
	log "device has no timeout(1); bounding per-call via WSH_TIMEOUT=${WSH_TIMEOUT}s only"
fi

mkdir -p "$OUTDIR"; OUTDIR=$(cd "$OUTDIR" && pwd)

# ---- metadata (queried from the device) ----------------------------------
MODEL=$(devq "getprop ro.product.model");       : "${MODEL:=unknown}"
SOC=$(devq "getprop ro.board.platform");         : "${SOC:=unknown}"
ANDROID=$(devq "getprop ro.build.version.release"); : "${ANDROID:=unknown}"
KERNEL=$(devq "uname -r");                        : "${KERNEL:=unknown}"
ARCH=$(devq "uname -m");                          : "${ARCH:=aarch64}"
PAGESIZE=$(devq "getconf PAGESIZE"); echo "$PAGESIZE" | grep -q '^[0-9]\{1,\}$' || PAGESIZE=4096
TS=$(date -u +%Y-%m-%dT%H:%M:%SZ)

cat > "$OUTDIR/arch_metadata.json" <<EOF
{
  "os": "Android",
  "architecture": "$ARCH",
  "page_size": "$PAGESIZE",
  "board": "$BOARD",
  "kernel": "$KERNEL",
  "cpu_isa": "$MODEL ($SOC)",
  "libc_type": "bionic",
  "libc_path": "$LIBC_PATH",
  "libc_version": "Android $ANDROID Bionic (libc.so)",
  "seed": $SEED,
  "iterations": $ITER,
  "perfunc_cap_s": $PERFUNC_CAP,
  "wsh_timeout_s": $WSH_TIMEOUT,
  "timestamp": "$TS"
}
EOF

log "Android SAL benchmark: $NFUNCS fns, seed=$SEED, iter=$ITER, per-call=${WSH_TIMEOUT}s, cap=${PERFUNC_CAP}s/fn, loadbin=${LOADBIN:-0}"
log "device: $MODEL (Android $ANDROID, $ARCH, ${PAGESIZE}B pages, kernel $KERNEL)"

# ---- clear prior device-side state so this run is self-contained ----------
dev "cd $DEVDIR && : > learnwitch.log" || true
for w in witchcraft-pocs witchcraft-abrt witchcraft-reads witchcraft-misc witchcraft-globals witchcraft-pocs-aliases; do
	dev "rm -f $DEVDIR/$w.log /tmp/$w.log" 2>/dev/null || true
done

# ---- run the corpus on-device --------------------------------------------
START=$(date +%s)
for fn in $CORPUS; do
	now=$(date +%s)
	[ $(( now - START )) -ge $(( TOTAL_HOURS * 3600 )) ] && { log "budget reached -- stopping before $fn"; break; }
	log " [+] $fn"
	# Build the per-function input and run it on the device. All ITER trials run
	# inside one wsh process (testfunc forks them); WSH_TIMEOUT bounds each call,
	# timeout(1) caps the function, ulimit -f caps the _Out_ stdout dumps.
	remote="cd $DEVDIR && \
printf '%stestfunc(%s, %s); exit(0);\n' '$LOADBIN_STMT' $fn $ITER > .sal_in && \
( ulimit -f $FSIZE_BLOCKS 2>/dev/null; ulimit -c 0 2>/dev/null; \
  WSH_TIMEOUT=$WSH_TIMEOUT ${TOPFX}./wsh -S ./scripts -s $SEED < .sal_in \
    > stdout_$fn.log 2> stderr_$fn.log ); rm -f .sal_in"
	dev "$remote" || true
done
END=$(date +%s); ELAPSED=$(( END - START ))

# prototypes() re-reads the device-side learnwitch.log; capture its dump here.
$ADB shell "cd $DEVDIR && printf '${LOADBIN_STMT}prototypes(); exit(0);\n' | ./wsh -S ./scripts -s $SEED" \
	> "$OUTDIR/prototypes.log" 2>/dev/null || true

# ---- pull results back ----------------------------------------------------
$ADB pull "$DEVDIR/learnwitch.log" "$OUTDIR/learnwitch.log" >/dev/null 2>&1 || true
for fn in $CORPUS; do
	$ADB pull "$DEVDIR/stdout_$fn.log" "$OUTDIR/stdout_$fn.log" >/dev/null 2>&1 || true
	$ADB pull "$DEVDIR/stderr_$fn.log" "$OUTDIR/stderr_$fn.log" >/dev/null 2>&1 || true
done
for w in witchcraft-pocs witchcraft-abrt witchcraft-reads witchcraft-misc witchcraft-globals witchcraft-pocs-aliases; do
	$ADB pull "$DEVDIR/$w.log" "$OUTDIR/$w.log" >/dev/null 2>&1 \
		|| $ADB pull "/tmp/$w.log" "$OUTDIR/$w.log" >/dev/null 2>&1 || true
done

# ---- summary (computed here against the pulled learnwitch.log) ------------
LW="$OUTDIR/learnwitch.log"
count(){ c=$(grep -c "$1" "$LW" 2>/dev/null || true); echo "${c:-0}"; }
tags=$(count '^TAG '); sigs=$(count '^SIG ')
in_c=$(count '_input_ptr'); out_c=$(count '_output_ptr'); exec_c=$(count '_exec_ptr')
uniq_tags=$(awk '$1=="TAG"{print "  "$3"  "$4"  "$5}' "$LW" 2>/dev/null | sort -u)
nfuncs_detected=$(echo "$uniq_tags" | awk 'NF{print $1}' | sort -u | grep -c . || echo 0)
{
	echo "=== wsh SAL annotation benchmark ($ARCH / Android / bionic) ==="
	echo "Date: $(date -u)"
	echo "Board: $BOARD   Device: $MODEL (Android $ANDROID)"
	echo "Kernel: $KERNEL   Pages: ${PAGESIZE}B   libc: Bionic ($LIBC_PATH)"
	echo "Trials/fn: $ITER (seed $SEED)   per-call: ${WSH_TIMEOUT}s   cap: ${PERFUNC_CAP}s/fn   loadbin: ${LOADBIN:-0}"
	echo
	echo "Total time: ${ELAPSED}s"
	echo "TAG entries: $tags   SIG records: $sigs   functions: $nfuncs_detected/$NFUNCS"
	echo "_input_ptr: $in_c   _output_ptr: $out_c   _exec_ptr: $exec_c"
	echo
	echo "Per-function breakdown:"; echo "---"; echo "$uniq_tags"; echo
	if [ "$in_c" -gt 0 ] && [ "$out_c" -gt 0 ]; then
		echo "PASS: both read and write faults detected over the campaign."
	else
		echo "WARN: did not observe both read and write faults (in=$in_c out=$out_c) -- try LOADBIN=1."
	fi
} > "$OUTDIR/sal_bench_summary.log"

# ---- trim bulky per-function stdout/stderr -------------------------------
for f in "$OUTDIR"/stdout_*.log "$OUTDIR"/stderr_*.log; do
	[ -f "$f" ] || continue
	sz=$(wc -c < "$f" 2>/dev/null || echo 0)
	if [ "${sz:-0}" -gt "$LOGCAP_BYTES" ]; then
		{ head -c "$LOGCAP_BYTES" "$f"; printf '\n... [truncated: %s bytes] ...\n' "$sz"; } > "$f.trim" && mv "$f.trim" "$f"
	fi
done

( cd "$(dirname "$OUTDIR")" && tar czf sal_bench_android.tgz "$(basename "$OUTDIR")" ) 2>/dev/null || true
echo
log "done in ${ELAPSED}s -- $tags TAGs, $sigs SIGs, $nfuncs_detected/$NFUNCS functions"
log "summary: $OUTDIR/sal_bench_summary.log"
log "next:    python3 aggregate.py   (scores results/galaxy-s9 alongside any others)"
