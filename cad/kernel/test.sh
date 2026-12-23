#!/usr/bin/env bash
# Builds and runs the kernel tests against the system OpenCascade (Ubuntu:
# apt install libocct-modeling-algorithms-dev libocct-data-exchange-dev).
set -euo pipefail
cd "$(dirname "$0")"
OUT="${TMPDIR:-/tmp}/cad_kernel_test"
INC="${OCCT_INCLUDE:-/usr/include/opencascade}"
# OpenCascade 7.8 merged the STL and STEP libraries into TKDESTL/TKDESTEP.
if [ -e "$(gcc -print-file-name=libTKDESTEP.so)" ]; then
  EXCHANGE="-lTKDESTL -lTKDESTEP -lTKXSBase"
else
  EXCHANGE="-lTKSTL -lTKSTEP -lTKSTEPAttr -lTKSTEPBase -lTKSTEP209 -lTKXSBase"
fi
LIBS="-lTKHLR $EXCHANGE -lTKFeat -lTKOffset -lTKFillet -lTKBool -lTKBO -lTKMesh -lTKShHealing -lTKPrim -lTKTopAlgo -lTKGeomAlgo -lTKBRep -lTKGeomBase -lTKG3d -lTKG2d -lTKMath -lTKernel"
g++ -std=c++17 -O1 -Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations -I"$INC" -c cad_kernel.cpp -o "$OUT.o"
gcc -std=c11 -O1 -Wall -c test_kernel.c -o "$OUT.test.o"
g++ "$OUT.test.o" "$OUT.o" $LIBS -o "$OUT"
"$OUT"
