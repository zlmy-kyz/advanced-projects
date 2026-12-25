#!/bin/bash
# KLayout antenna deck in two runs, because one run needs more memory than this machine has: "m" = gate/contact rules, metal ratios (Ant.b/e), Ant.g-i;
# "v" = via ratios (Ant.d/f). The deck is the PDK's own, only the ratios that a run does not use are not computed. JSON = other limits (for tests)
cd /foss/designs/adv3-asic; : "${RUN:?set RUN}"; T=${TOP:-chip}; K=/foss/pdks/ihp-sg13g2/libs.tech/klayout; O=$RUN/${DRCDIR:-drc_ant2}; mkdir -p $O; G=${GDS:-$(ls $RUN/${T}_fill2.gds 2>/dev/null || echo $RUN/${T}_fill.gds)}
python3 - $K/tech/drc/rule_decks/antenna.drc $O <<'P' || exit 1
import sys
s = open(sys.argv[1]).read()
def sub(a, b):
    global s
    assert s.count(a) == 1, (s.count(a), a); s = s.replace(a, b)
sub("  # Compute ratio and store in hash\n", "  if var != $part\n    previous = layer\n    next\n  end\n  # Compute ratio and store in hash\n")
sub("steps.each_with_index do |step, idx|\n  met_name", "($part == 'm' ? steps : []).each_with_index do |step, idx|\n  met_name")
sub("via_steps.each_with_index do |step, idx|\n  via_name", "($part == 'v' ? via_steps : []).each_with_index do |step, idx|\n  via_name")
s += "\nlogger.info('antenna part ' + $part + ' completed in full')\n"
open(sys.argv[2] + "/antenna_split.drc", "w").write(s)
P
cp $K/tech/drc/rule_decks/layers_def.drc $O/ 2>/dev/null
for p in ${PARTS:-m v}; do s=$SECONDS
  klayout -b -r $O/antenna_split.drc -rd part=$p -rd threads=${THR:-2} -rd drc_json_default=$K/tech/drc/rule_decks/sg13g2_tech_default.json -rd drc_json=${JSON:-$K/python/sg13g2_pycell_lib/sg13g2_tech_mod.json} \
    -rd run_mode=deep -rd topcell=$T -rd input=$PWD/$G -rd report=$PWD/$O/ant_$p.lyrdb -rd log=$PWD/$O/ant_$p.log > $O/ant_$p.out 2>&1; r=$?
  if [ $r = 0 ] && grep -q "completed in full" $O/ant_$p.log; then echo "antenna $p: $(python3 pnr/lyrdb.py $O/ant_$p.lyrdb) ($((SECONDS-s)) s)"; else echo "antenna $p: NOT FINISHED (exit $r)"; tail -3 $O/ant_$p.out; fi
done
