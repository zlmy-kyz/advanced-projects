@echo off
rem 一键：综合、布局布线、报告、码流。用法：fpga\build.bat [发射宽度] [div8]   频率 = 8000/div8 MHz
setlocal
set W=%1
if "%W%"=="" set W=3
set D=%2
if "%D%"=="" set D=80
cd /d %~dp0..
if not exist build\vivado mkdir build\vivado
call vivado -mode batch -notrace -journal build\vivado\w%W%_%D%.jou -log build\vivado\w%W%_%D%.log -source fpga\build.tcl -tclargs w=%W% div8=%D%
if errorlevel 1 (echo 失败，看 build\vivado\w%W%_%D%.log & exit /b 1)
type results\vivado_summary.csv
