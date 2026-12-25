#!/bin/bash
# LVS: Magic extracts the real GDS (SRAMs as black boxes from their LEF), netgen compares the cells down to transistors, lvs_top.py the top level with the routed netlist
cd /foss/designs/adv3-asic; : "${RUN:?set RUN to an output dir}"; T=${TOP:-chip}; P=/foss/pdks/ihp-sg13g2; R=$P/libs.ref; O=$RUN/lvs; rm -rf $O; mkdir -p $O; s=$SECONDS
S1=RM_IHPSG13_1P_1024x32_c2_bm_bist; S2=RM_IHPSG13_1P_256x16_c2_bm_bist; A=$PWD
cat > $O/ext.tcl <<E
crashbackups stop
drc off
lef read $R/ez130_8t/lef/ez130_sg13g2_tech.lef
lef read $R/sg13g2_sram/lef/$S1.lef
lef read $R/sg13g2_sram/lef/$S2.lef
gds noduplicates true
gds drccheck no
gds read $A/$RUN/$T.gds
load $T
select top cell
extract path $A/$O
extract no all
extract do local
extract unique notopports
extract all
ext2spice lvs
ext2spice -p $A/$O -o $A/$O/$T.spice
quit -noprompt
E
( cd $O; magic -dnull -noconsole -rcfile $P/libs.tech/magic/ihp-sg13g2.magicrc ext.tcl < /dev/null > ext.log 2>&1 ); echo "extract $((SECONDS-s)) s, $(grep -c '^X' $O/$T.spice) lines X, $(ls -la $O/$T.spice | awk '{print $5}') bytes"
python3 pnr/lvs_prep.py $R/ez130_8t/cdl/ez130_8t.cdl $RUN/${T}_pwr.v $O
cat > $O/lvs.tcl <<E
set la [readnet spice $O/$T.spice]
set ne [readnet spice $O/cells.spice]
readnet verilog $O/sch.v \$ne
lvs "\$la $T" "\$ne $T" $P/libs.tech/netgen/ihp-sg13g2_setup.tcl $O/lvs.rpt -blackbox -json
E
# netgen compares every cell in about a minute; on the whole chip it gives no answer (stopped after 8 minutes in the review), so it gets a time limit and lvs_top.py judges the top level
timeout ${NGT:-150} netgen -batch source $O/lvs.tcl < /dev/null > $O/netgen.log 2>&1 & python3 pnr/lvs_top.py $O/$T.spice $O/sch.v $T > $O/top.txt 2>&1; wait
python3 - $O $T <<'P'
import re, sys
o, t = sys.argv[1:]; r = open(o + '/lvs.rpt').read(); eq = set(re.findall(r'Device classes (\S+) and \1 are equivalent', r)); s = open(o + '/sch.v').read()
c = {x for x in re.findall(r'^\s*([A-Z][A-Za-z0-9_]*)\s+\S+\s*\(', s, re.M)}; m = sorted(x for x in c - eq if not x.startswith('RM_')); top = 'RESULT: same circuit, unique match' in open(o + '/top.txt').read()
n = re.search(r'nets: layout (\d+) netlist (\d+)', open(o + '/top.txt').read())
print(f'lvs cells: {len(c & eq)} of {len(c)} cell types equivalent, black boxes {sorted(x for x in c if x.startswith("RM_"))}, not equivalent: {m}'); print(f'lvs top: nets {n[1] if n else "?"} / {n[2] if n else "?"}, {"same circuit" if top else "NOT the same"}')
print('lvs: ' + ('clean' if top and not m and len(c) > 50 else 'NOT CLEAN'))
P
echo "== $RUN lvs $((SECONDS-s)) s"
