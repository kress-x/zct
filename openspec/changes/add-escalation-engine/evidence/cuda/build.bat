@echo off
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul
cd /d "%~dp0"
set "CUDA=C:\Program Files\NVIDIA GPU Computing Toolkit\CUDA\v13.1"
"%CUDA%\bin\nvcc.exe" -O3 -arch=sm_89 -cubin kernel.cu -o kernel.cubin || exit /b 1
cl /nologo /O2 /EHsc /std:c++17 host.cpp /I"%CUDA%\include" /link /LIBPATH:"%CUDA%\lib\x64" cuda.lib delayimp.lib /DELAYLOAD:nvcuda.dll || exit /b 1
