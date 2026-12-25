#!/bin/bash
# Temporary benchmark dispatcher.
set -uo pipefail
. scripts/bench/lib.sh
log=$1; shift
ND="GCC_GENERATE_DEBUGGING_SYMBOLS=NO"
case "$1 $*" in
  build-for-testing*)
    sysctl -n machdep.cpu.brand_string hw.ncpu hw.memsize
    build base; mv "$DERIVED_DATA" "$DERIVED_DATA.keep"
    build nodebug $ND
    build wmo-all $ND SWIFT_COMPILATION_MODE=wholemodule
    [ $(elapsed) -lt 850 ] && build wmo-tests $ND 'SWIFT_COMPILATION_MODE=$(CI_MODE_$(TARGET_NAME):default=singlefile)' CI_MODE_PurgeTests=wholemodule
    rm -rf "$DERIVED_DATA"; mv "$DERIVED_DATA.keep" "$DERIVED_DATA" ;;
  *skip-testing*)
    tests seq 1; tests par2 2; tests par3 3; tests par4 4
    [ $(elapsed) -lt 850 ] && tests par3iso 3 isolate
    [ $(elapsed) -lt 950 ] && tests par3again 3 ;;
  *ProcessRunnerTests*)
    mkdir -p "$T/stats"
    CACHING=NO build stats 'OTHER_SWIFT_FLAGS=$(inherited) -Xfrontend -stats-output-dir -Xfrontend '"$T/stats"
    python3 - "$T/stats" <<'P'
import json,glob,sys,os
rows=[]
for f in glob.glob(sys.argv[1]+"/*.json"):
    d=json.load(open(f)); n=os.path.basename(f)
    rows.append((d.get("Frontend.NumInstructionsExecuted",0)/1e9,sum(v for k,v in d.items() if k.endswith(".wall") and k.startswith("time.swift.") and k.count(".")==3) ,n))
rows.sort(reverse=True); print("BENCH stats jobs",len(rows),"Ginstr",round(sum(r[0] for r in rows)))
for r in rows[:45]: print("  %7.1f G  %s"%(r[0],r[2][:150]))
P
    [ $(elapsed) -lt 300 ] && build base-warm ;;
  *)
    CACHING=NO build nocache $ND
    [ $(elapsed) -lt 300 ] && build nodebug-warm $ND ;;
esac
touch "$log"; exit 0
