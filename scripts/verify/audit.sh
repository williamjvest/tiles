#!/bin/zsh
# The render audit: the tile gallery at every Text Size, Standardized and Dynamic, and real pages of each camera
# lineup at phone and iPad sizes, Text Sizes and appearances, each with the alignment audit (nothing cut off, every
# tile lined up). Prints the renders that aren't clean, then a count; exits 1 if any.
#
#   scripts/verify/audit.sh [out-dir]          (default qa-out/audit; about 1,500 renders, in one process)
#   AUDIT_LIMIT=20 scripts/verify/audit.sh      (the first 20: a quick look that the audit runs)
set -u
R=$(cd "$(dirname "$0")/../.." && pwd)
OUT=${1:-$R/qa-out/audit}
WORK=$(mktemp -d)
trap 'rm -rf $WORK' EXIT
(cd $R/Packages/CameraKit && swift build --product dashboard-snapshot --build-path $WORK/build >/dev/null 2>&1) \
  || { echo "dashboard-snapshot didn't build"; exit 2; }
B=$(cd $R/Packages/CameraKit && swift build --build-path $WORK/build --show-bin-path)/dashboard-snapshot
rm -rf $OUT && mkdir -p $OUT

jobs=$WORK/jobs
: > $jobs
for scale in 1.0 1.1 1.2 1.3 1.4 1.5; do
  for dyn in - dynamic; do echo "g $scale $dyn - - 0x0" >> $jobs; done
done
for scale in 1.0 1.2 1.5; do for dyn in - dynamic; do for look in - custom; do
  for bodies in venice2 fx3 fx6 burano alexaMini pyxis12k venice2,fx3 venice2,fx6 venice2,venice2,fx3,burano; do
    for size in 393x759 759x372 375x647 647x375 393x852 852x393 402x874 874x402 1180x820 820x1180 1366x1024 1024x1366 \
                1133x744 744x1133; do
      echo "p $scale $dyn $look $bodies $size" >> $jobs
    done
  done
done; done; done

batch=$WORK/batch.jsonl
head -n ${AUDIT_LIMIT:-100000} $jobs | python3 -c '
import json, os, sys
out = sys.argv[1]
for raw in sys.stdin:
    parts = raw.split()
    if len(parts) != 6:
        continue
    kind, scale, dyn, look, bodies, size = parts
    bodies_slug = bodies.replace(",", "-")
    name = f"{kind}-{scale}-{dyn}-{look}-{bodies_slug}-{size}"
    env = {"CC_SNAPSHOT_TEXT_SCALE": scale}
    if dyn != "-":
        env["CC_SNAPSHOT_TEXT_SIZE"] = "dynamic"
    if look != "-":
        env["CC_SNAPSHOT_APPEARANCE"] = "custom"
    if kind == "g":
        env["CC_SNAPSHOT_SCALE"] = "1"
        job = {"output": os.path.join(out, f"{name}.png"), "width": 0, "height": 0, "mode": "gallery",
               "env": env, "log": os.path.join(out, f"{name}.log")}
    else:
        if bodies == "pyxis12k":
            env["CC_SNAPSHOT_PYXIS"] = "1"
        else:
            env["CC_SNAPSHOT_BODIES"] = bodies
        env["CC_SNAPSHOT_AUDIT"] = "1"
        w, h = size.split("x", 1)
        job = {"output": os.path.join(out, f"{name}.png"), "width": int(w), "height": int(h), "mode": "window",
               "env": env, "log": os.path.join(out, f"{name}.log")}
    print(json.dumps(job))
' "$OUT" > "$batch"

# Render every job in a single dashboard-snapshot process so macOS WindowServer doesn't leak connections across spawns.
"$B" --batch "$batch" || true

for log in $OUT/*.log(N); do
  name=${log:t:r}
  grep -q "every tile lines up" "$log" || echo "NOT CLEAN $name: $(grep -m2 ALIGNMENT "$log" | tr '\n' ' ')"
done
logs=($OUT/*.log(N))
total=${#logs}
bad=0
for log in $logs; do
  grep -q "every tile lines up" "$log" || ((bad++))
done
echo "audit: $total renders, $bad not clean"
[ $total -gt 0 ] && [ $bad -eq 0 ]
