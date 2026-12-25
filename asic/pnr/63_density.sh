#!/bin/bash
# the PDK's density deck on the filled layout (about 3.5 GB of memory, run it alone)
cd /foss/designs/adv3-asic; : "${RUN:?set RUN}"; T=${TOP:-chip}; O=$RUN/drc_dens; rm -rf $O; mkdir -p $O; s=$SECONDS
python3 /foss/pdks/ihp-sg13g2/libs.tech/klayout/tech/drc/run_drc.py --path=${GDS:-$(ls $RUN/${T}_fill2.gds 2>/dev/null || echo $RUN/${T}_fill.gds)} --topcell=$T --run_dir=$O --mp=1 --density_only --density_thr=${THR:-3} > $O.log 2>&1; r=$?
f=$(ls $O/*density*.lyrdb 2>/dev/null | head -1); g=${f%.lyrdb}.log
if [ -n "$f" ] && grep -q "completed in" $g; then echo "density: exit $r $(python3 pnr/lyrdb.py $f) ($((SECONDS-s)) s)"; else echo "density: NOT FINISHED (exit $r)"; tail -5 $O.log; fi
