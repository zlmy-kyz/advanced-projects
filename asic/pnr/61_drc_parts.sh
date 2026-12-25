#!/bin/bash
# the full DRC in small parts for a machine with little memory: every part is its own process and gives its memory back. Together with the antenna
# deck (60_drc.sh --antenna_only) the parts cover the same rules as one full run; the table lists are checked against the PDK directory first.
# Two workers take parts from the queue; a part starts only with enough free memory and is repeated when guard.sh had to stop it.
cd /foss/designs/adv3-asic; export RUN GDS ANT= MP=1; D=/foss/pdks/ihp-sg13g2/libs.tech/klayout/tech/drc/rule_decks; Q=${Q:-$RUN/drcq}; mkdir -p $Q
declare -A P=( [metal]="metal1 metaln" [mfill]="metalnfiller" [via]="via1 vian"
  [top]="topvia1 topmetal1 topmetal1filler topvia2 topmetal2 topmetal2filler passiv sealring mim copperpillar pad solderbump metalslits lbe"
  [afill]="activfiller" [pfill]="gatpolyfiller" [active]="nwell pwellblock nbulay activ thickgateox" [poly]="gatpoly psd cont contbar" [bulk]="npnsubstratetie schottkydiode latchup"
  [geom]="offgrid angle" [extra]="-" )
have=$(for k in "${!P[@]}"; do printf '%s\n' ${P[$k]}; done | grep -vE "^(-|offgrid|angle)$" | sort); want=$(ls $D/feol $D/beol | grep "\.drc$" | sed -E 's/^[0-9]+_[0-9]+_//; s/\.drc$//' | sort)
[ "$have" = "$want" ] || { echo "table lists differ from the PDK:"; diff <(echo "$have") <(echo "$want"); exit 1; }
free_mb() { awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo; }
worker() {   # $1 = memory needed to start, $2 = guard limit
  [ $1 -ge 99999 ] && return
  for p in ${PARTS:-mfill afill pfill metal active via top poly bulk geom extra}; do
    mkdir $Q/$p.lock 2>/dev/null || continue
    if [ $p = extra ]; then a="--no_feol --no_beol"; else a=$(printf -- '--table=%s ' ${P[$p]}); fi
    for t in 1 2 3 4 5 6; do
      while [ $(free_mb) -lt $1 ]; do [ $1 -ge 99999 ] && return; sleep 10; done
      DRCDIR=drc_$p bash pnr/guard.sh $2 bash pnr/60_drc.sh $a --density_thr=${THR:-5} > $Q/$p.txt 2>&1; r=$?; [ $r = 9 ] || break; echo "$(date +%H:%M) $p stopped by the memory guard, try $t"; sleep 60
    done
    grep -q lyrdb $Q/$p.txt || { echo "$(date +%H:%M) $p: NO RESULT, run it again alone (PARTS=$p W2=99999)"; continue; }
    echo "$(date +%H:%M) $p: $(grep -E "lyrdb|exit" $Q/$p.txt | sed -E 's/--table=[a-z0-9]+ ?//g' | paste -sd' ')"
  done; }
worker 2800 300 & sleep 45; worker ${W2:-4200} 1000 & wait          # W2=99999: one part at a time, for the big ones; echo "all parts done"
