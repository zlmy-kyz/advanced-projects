@echo off
rem 一键：综合、布局布线、报告、码流。用法：fpga\build.bat [发射宽度] [div8] [close 或 impl]   频率 = 8000/div8 MHz
rem 默认 3 50 close = 三发 160 MHz，约 50 分钟；低频（div8 在 80 以上）用 impl，十几分钟
setlocal
set W=%1
if "%W%"=="" set W=3
set D=%2
if "%D%"=="" set D=50
set F=%3
if "%F%"=="" set F=close
cd /d %~dp0..
if not exist build\vivado mkdir build\vivado
call vivado -mode batch -notrace -journal build\vivado\w%W%_%D%.jou -log build\vivado\w%W%_%D%.log -source fpga\build.tcl -tclargs w=%W% div8=%D% flow=%F%
if errorlevel 1 (echo 失败，看 build\vivado\w%W%_%D%.log & exit /b 1)
type results\vivado_summary.csv
