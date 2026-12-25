#!/bin/bash
# replaces the macro's active and poly fill in chip_fill.gds, result chip_fill2.gds; then proves that nothing else changed (fill_diff.py)
cd /foss/designs/adv3-asic; : "${RUN:?set RUN}"; T=${TOP:-chip}; I=${I:-$RUN/${T}_fill.gds}; O=${O:-$RUN/${T}_fill2.gds}; F=$RUN/fa; N=${N:-4}; rm -rf $F; mkdir -p $F; s=$SECONDS
python3 -c "
import re; d=re.search(r'DIEAREA (.*?);', open('$RUN/$T.def').read(1000000)).group(1); u=int(re.search(r'DISTANCE MICRONS (\d+)', open('$RUN/$T.def').read(1000000)).group(1))
import json; p=[int(x)*1000//u for x in re.findall(r'-?\d+', d)]; json.dump(p[:4], open('$F/bbox.json','w')); print('die (nm):', p[:4])"
P="klayout -b -r pnr/fill_act.py -rd i=$I -rd top=$T -rd dir=$F -rd parts=$N"
for ((k=0;k<N;k++)); do $P -rd mode=calc -rd part=$k > $F/p$k.log 2>&1 & done; wait; tail -qn 2 $F/p*.log; echo "calc $((SECONDS-s)) s"; [ $(ls $F/part*.json | wc -l) = $N ] || exit 1
$P -rd mode=join -rd o=$O -rd target=${TARGET:-36.0} || exit 1; echo "join $((SECONDS-s)) s"
klayout -b -r pnr/fill_diff.py -rd a=$I -rd b=$O; echo "total $((SECONDS-s)) s"
