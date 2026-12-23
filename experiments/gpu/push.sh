#!/bin/sh
# Copies the sources to the PC and builds them there.
cd "$(dirname "$0")"; H=chris@kdsk0-win11.netbird.selfhosted
scp -q -o BatchMode=yes build.bat bench.cu core.h node.h orig.c checker.c $H:AppData/Local/Temp/native-poc/ && ssh -o BatchMode=yes $H '%TEMP%\native-poc\build.bat' 2>&1 | grep -vi 'warning C4' | tail -${1:-15}
