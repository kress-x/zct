@echo off
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul
cd /d "%~dp0"
cl /nologo /O2 /std:c17 /c orig.c /Foorig.obj || exit /b 1
"C:\Program Files\NVIDIA GPU Computing Toolkit\CUDA\v13.1\bin\nvcc.exe" -O3 -arch=sm_89 -std=c++20 -Xcompiler /O2 -diag-suppress=20039 bench.cu orig.obj -o bench.exe || exit /b 1
