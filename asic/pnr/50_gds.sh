#!/bin/bash
# merge routed DEF with the real layouts of cells and SRAMs -> $RUN/$TOP.gds
cd /foss/designs/adv3-asic; : "${RUN:?set RUN to an output dir}"; T=${TOP:-chip}; P=/foss/pdks/ihp-sg13g2; R=$P/libs.ref; K=$P/libs.tech/klayout/tech; s=$SECONDS
S1=RM_IHPSG13_1P_1024x32_c2_bm_bist; S2=RM_IHPSG13_1P_256x16_c2_bm_bist
python3 /usr/local/lib/python3.12/dist-packages/librelane/scripts/klayout/stream_out.py -o $RUN/$T.gds \
  -l $R/ez130_8t/lef/ez130_sg13g2_tech.lef -l $R/ez130_8t/lef/ez130_8t.lef -l $R/sg13g2_sram/lef/$S1.lef -l $R/sg13g2_sram/lef/$S2.lef \
  -T $K/sg13g2.lyt -P $K/sg13g2.lyp -M $K/sg13g2.map \
  -w $R/ez130_8t/gds/ez130_8t.gds -w $R/sg13g2_sram/gds/$S1.gds -w $R/sg13g2_sram/gds/$S2.gds -t $T $RUN/$T.def > $RUN/50_gds.log 2>&1; r=$?
echo "== $RUN gds exit $r $((SECONDS-s)) s $(ls -la $RUN/$T.gds 2>/dev/null | awk '{print $5}') bytes"; grep -i "error\|warn\|missing\|orphan" $RUN/50_gds.log | sort | uniq -c | head; [ $r = 0 ] || tail -5 $RUN/50_gds.log; exit $r
