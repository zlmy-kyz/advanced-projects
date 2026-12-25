#!/bin/bash
# coprocessor self test (6 image sizes, overlap with the CPU, dot products) and the serial receive path on the netlist; 'Q' ends the program
cd ~/t7/gl_$1; printf Q > q.rx; printf 'hello netlist\004' > e.rx; S=~/t7/s10/build/sw
( SEED=15 timeout 3000 ./m/Vchip $S/sobel.bin 60000000 q.rx > sobel.out 2>&1; echo "sobel exit $?" ) & ( SEED=16 timeout 3000 ./m/Vchip $S/echo.bin 3000000 e.rx > echo.out 2>&1; echo "echo exit $?" ) & wait
tr -d '\r' < sobel.out; echo ==; tr -d '\r' < echo.out | tail -8
