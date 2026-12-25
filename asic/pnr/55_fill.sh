#!/bin/bash
# active / poly / metal fill, in pieces: all at once needs more memory than this machine has.
# active, poly, top metals: the PDK macros, window by window (fillwin.py). Metal1-Metal5: our own windowed fill (fill2.py), denser than the PDK pattern, which stays below 35 %
cd /foss/designs/adv3-asic; : "${RUN:?set RUN to an output dir}"; T=${TOP:-chip}; K=/foss/pdks/ihp-sg13g2/libs.tech/klayout/tech; L=$RUN/55_fill.log; N=${FN:-3}; W=$RUN/fw; mkdir -p $W
[ -n "$OOM" ] && echo $OOM > /proc/self/oom_score_adj        # OOM=1000: if memory runs out, kill this and not a router running next to it
step() { local s=$SECONDS n=$1; shift; "$@" >> $L 2>&1; local r=$?; echo "fill $n: exit $r $((SECONDS-s)) s"; [ $r = 0 ] || { tail -3 $L; exit $r; }; }
[ -n "$RESUME" ] || : > $L      # RESUME=1: keep the windows that are done (an interrupted one leaves no output file)
[ -n "$RESUME" ] || step cut klayout -b -r pnr/fillwin.py -rd mode=cut -rd i=$RUN/$T.gds -rd top=$T -rd dir=$W -rd n=$N
for ((x=0;x<N;x++)); do for ((y=0;y<N;y++)); do [ -n "$RESUME" ] && [ -s $W/f$x$y.gds ] && continue; step win$x$y klayout -n sg13g2 -zz -r $K/scripts/filler.py -rd output_file=$W/f$x$y.gds -rd no_metal=1 $W/w$x$y.gds; done; done
step join klayout -b -r pnr/fillwin.py -rd mode=join -rd i=$RUN/$T.gds -rd top=$T -rd dir=$W -rd n=$N -rd o=$W/act.gds
step metal klayout -b -r pnr/fill2.py -rd i=$W/act.gds -rd o=$RUN/${T}_fill.gds -rd top=$T
grep density $L; echo "== $RUN fill $SECONDS s $(stat -c %s $RUN/${T}_fill.gds) bytes"
