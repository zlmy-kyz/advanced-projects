#!/bin/bash
# full KLayout DRC with antenna rules (ANT= leaves them out; --density_thr sets the thread count of every deck: fewer threads, less memory). extra args are passed on (e.g. --table=latchup). Density is checked separately after fill
cd /foss/designs/adv3-asic; : "${RUN:?set RUN to an output dir}"; T=${TOP:-chip}; O=$RUN/${DRCDIR:-drc}; s=$SECONDS; r=old
[ -n "$SKIP" ] || { rm -rf $O; mkdir -p $O
python3 /foss/pdks/ihp-sg13g2/libs.tech/klayout/tech/drc/run_drc.py --path=${GDS:-$RUN/$T.gds} --topcell=$T --run_dir=$O --mp=${MP:-6} --no_density ${ANT---antenna} "$@" > $O.log 2>&1; r=$?; }
echo "== $RUN drc $* exit $r $((SECONDS-s)) s"; for f in $O/*.lyrdb; do g=${f%.lyrdb}.log
  # chip_full is the merged report of a run with several decks and has no log of its own: every deck's log must show the end mark
  if [ -f $g ]; then L=$g; else L=$(ls $O/*_${T}_*.log 2>/dev/null | sort -u); fi
  if [ -n "$L" ] && [ $(grep -l "completed in" $L | wc -l) = $(echo $L | wc -w) ]; then echo "$(basename $f): $(python3 pnr/lyrdb.py $f)"; else echo "$(basename $f): NOT FINISHED, no result"; fi; done; grep -i "error" $O.log | grep -v "0 error(s)\|====\|Check Failed" | head -5
