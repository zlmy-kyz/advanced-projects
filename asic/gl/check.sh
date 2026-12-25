#!/bin/bash
# check.sh name : judge the outputs that run_all.sh and run_sobel.sh left in ~/t7/gl_<name>; every line must say ok
cd ~/t7/gl_$1; A=/mnt/d/EDA/designs/adv3-asic; t() { tr -d '\r\0' < $1.out; }; bad=0
is() { if [ "$2" = 0 ]; then echo "ok    $1"; else echo "WRONG $1"; bad=1; fi; }
for f in hello hello2 irq irq2 ctest cm; do t $f | grep -aq "back in the boot program"; is "$f ended by itself" $?; done
diff <(sed 's/[ \r]*$//' $A/sw/ctest/expected.txt | grep .) <(t ctest | sed 's/ *$//' | grep . | grep -avE "boot|BOOT") > /dev/null; is "ctest = expected.txt" $?
for f in irq irq2; do t $f | grep -aqE ", 0 wrong results"; is "$f 0 wrong results" $?; done
# 12 iterations take 17 ms, so CoreMark always reports the one error "at least 10 secs"; nothing else may be wrong. 0x755b = crc of the RTL simulation
[ "$(t cm | grep -aoE "crc(list|matrix|state|final) *: 0x[0-9a-f]+" | grep -oE "0x.*" | paste -sd' ')" = "0xe714 0x1fd7 0x8e3a 0x755b" ]; is "CoreMark crcs" $?
[ "$(t cm | grep -a "ERROR")" = "ERROR! Must execute for at least 10 secs for a valid result!" ]; is "CoreMark: only the run time is reported" $?
t echo | grep -aq "hello netlist"; is "echo returns the text" $?
t sobel | grep -aiqE "wrong|fail|mismatch"; [ $? != 0 ]; is "sobel no mismatch" $?; [ $(t sobel | grep -aic "ok") -gt 0 ]; is "sobel self test ok" $?
t cm | grep -a "CoreMark/MHz"; [ $bad = 0 ] && echo "all ok" || { echo "NOT ALL OK"; exit 1; }
