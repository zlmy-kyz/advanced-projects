#!/bin/bash
# the whole fill in a few minutes, chip.gds -> chip_fill2.gds, for a layout whose top metals (power grid, SRAMs) are the same as in OLD, which was filled by 55_fill.sh:
# TopMetal1/2 fill is taken over from OLD (checked: no difference on the drawn layers), Metal1-5 and active are computed at the same time. 55/56 are the way from scratch
cd /foss/designs/adv3-asic; : "${RUN:?set RUN}" "${OLD:?set OLD to a filled layout}"; T=${TOP:-chip}; I=$RUN/$T.gds; O=$RUN/${T}_fill2.gds; F=$RUN/fa; N=${N:-4}; rm -rf $F; mkdir -p $F; s=$SECONDS
python3 -c "
import re, json; t=open('$RUN/$T.def').read(1000000); d=re.search(r'DIEAREA (.*?);', t).group(1); u=int(re.search(r'DISTANCE MICRONS (\d+)', t).group(1))
p=[int(x)*1000//u for x in re.findall(r'-?\d+', d)]; json.dump(p[:4], open('$F/bbox.json','w')); print('die (nm):', p[:4])"
P="klayout -b -r pnr/fill_act.py -rd top=$T -rd dir=$F -rd parts=$N"
for m in 8 10 30 50 67; do klayout -b -r pnr/fill2.py -rd i=$I -rd top=$T -rd layer=$m -rd bbox=$F/bbox.json -rd o=$F/m$m.gds > $F/m$m.log 2>&1 & done
for ((k=0;k<N;k++)); do $P -rd i=$I -rd mode=calc -rd part=$k > $F/p$k.log 2>&1 & done; wait; tail -qn 1 $F/m*.log $F/p*.log; echo "calc $((SECONDS-s)) s"
[ $(ls $F/part*.json $F/m*.gds | wc -l) = $((N+5)) ] || { echo "a part is missing"; exit 1; }
klayout -b -r pnr/fill_join.py -rd mode=join -rd i=$I -rd top=$T -rd old=$OLD -rd dir=$F -rd o=$RUN/${T}_fill.gds || exit 1
$P -rd i=$RUN/${T}_fill.gds -rd mode=join -rd o=$O -rd target=${TARGET:-36.0} || exit 1; echo "join $((SECONDS-s)) s"
klayout -b -r pnr/fill_join.py -rd mode=check -rd i=$I -rd o=$O; echo "fill total $((SECONDS-s)) s"
