#!/bin/bash
# formal equivalence: RTL -> synthesis netlist (NET) -> routed netlist (CHIP). Flops and SRAM pins are the cut points, ABC proves the logic between them.
# RTL side: same yosys front end as the synthesis, without abc and mapping, so it cannot see an RTL construct that the front end itself reads wrongly.
# Then the counter-example: the same check on a netlist with one gate exchanged has to fail. (Scripts from the independent review.)
cd /foss/designs/adv3-asic; NET=${NET:-out/e3/net.v}; : "${CHIP:?set CHIP to the routed netlist}"; L=/foss/pdks/ihp-sg13g2/libs.ref/ez130_8t/lib/ez130_8t_tt_1p20v_25c.lib.gz; O=out/eq; mkdir -p $O; rm -f $O/cec_*.txt; s=$SECONDS
python3 - $CHIP $O/bad.v <<'P'
import re, sys
s = open(sys.argv[1]).read(); m = list(re.finditer(r"^\s*NAND2X1 ", s, re.M)); m = m[len(m) // 2]; open(sys.argv[2], "w").write(s[:m.start()] + m[0].replace("NAND2X1", "NOR2X1") + s[m.end():])
P
[ -n "$RTL" ] && { yosys -Q -T -l $O/rtl.log -c eq/rtl2gate.tcl > /dev/null 2> $O/rtl.err || { tail -3 $O/rtl.err; exit 1; }; } &
for x in net:$NET chip:$CHIP bad:$O/bad.v; do python3 eq/nl2blif.py $L ${x#*:} $O/${x%%:*}.blif & done; wait
v() { grep -aE "^Networks are|NOT EQUIVALENT|UNDECIDED" $1 | head -1 | cut -c1-80; }
( cd $O; timeout 600 yosys-abc -c "cec net.blif chip.blif" > cec_chip.txt 2>&1; echo "synthesis netlist = routed netlist: $(v cec_chip.txt)" ) &
( cd $O; timeout 600 yosys-abc -c "cec net.blif bad.blif" > cec_bad.txt 2>&1; echo "one gate exchanged (must be NOT equivalent): $(v cec_bad.txt)" ) &
if [ -n "$RTL" ]; then for x in rtl:$O/rtl.v net:$NET; do python3 eq/nl2blif.py $L ${x#*:} $O/${x%%:*}_ns.blif ns & done; wait
  ( cd $O; python3 ../../eq/regmatch.py rtl_ns.blif net_ns.blif rtl_m.blif net_m.blif | grep -E "no partner|differ"; timeout 1500 yosys-abc -c "cec -C 100000 -T 1400 rtl_m.blif net_m.blif" > cec_rtl.txt 2>&1; echo "RTL = synthesis netlist: $(v cec_rtl.txt)" ); fi
wait; e="Networks are equivalent"; ok=1; grep -q "$e" $O/cec_chip.txt || ok=0; grep -q "NOT EQUIVALENT" $O/cec_bad.txt || ok=0; [ -z "$RTL" ] || grep -q "$e" $O/cec_rtl.txt || ok=0
echo "eq: $([ $ok = 1 ] && echo clean || echo NOT CLEAN), chip.v = $NET$([ -n "$RTL" ] && echo " = RTL"), counter-example found ($((SECONDS-s)) s)"
