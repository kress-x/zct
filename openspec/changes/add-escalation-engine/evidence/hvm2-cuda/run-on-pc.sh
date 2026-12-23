#!/bin/bash
# Compiles an .hvm file with HVM2's CUDA runtime on the Windows PC, runs it there and prints the result.
# Usage: run-on-pc.sh <file.hvm> [runs, default 1] [seconds before a run is killed, default 60]
# Needs the patched hvm tool next to this script (HVM2/target/release/hvm). Uses %TEMP%\hvm2-poc on the PC.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
file=${1:?usage: run-on-pc.sh <file.hvm> [runs] [seconds]}
runs=${2:-1} limit=${3:-60}
[[ $runs$limit =~ ^[0-9]+$ ]] || { echo "runs and seconds must be numbers" >&2; exit 2; }
host=chris@kdsk0-win11.netbird.selfhosted
name=$(basename "$file" .hvm)
[ "$name" != main ] || name=$(basename "$(cd "$(dirname "$file")" && pwd)")
name=$(printf %s "$name" | tr -c 'A-Za-z0-9_' _)
mkdir -p "$here/gen"
"$here/HVM2/target/release/hvm" gen-cu "$file" > "$here/gen/$name.cu"
ssh -o BatchMode=yes "$host" 'if not exist %TEMP%\hvm2-poc mkdir %TEMP%\hvm2-poc'
scp -q -o BatchMode=yes "$here/build.bat" "$here/run.ps1" "$here/gen/$name.cu" "$host:AppData/Local/Temp/hvm2-poc/"
log=$(ssh -o BatchMode=yes "$host" "%TEMP%\\hvm2-poc\\build.bat $name" 2>&1) || { printf '%s\n' "$log" >&2; exit 1; }
ssh -o BatchMode=yes "$host" "powershell -NoProfile -ExecutionPolicy Bypass -File %TEMP%\\hvm2-poc\\run.ps1 $name $runs $limit"
