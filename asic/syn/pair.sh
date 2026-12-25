#!/bin/bash
B=/foss/designs/adv3-asic/syn; cd $B/..
(DIE=2400 bash $B/go.sh c4 "7 2.4" syn/abc_nf.script) & (MAC=a1 VDEF="-DBKW=3" bash $B/go.sh c8 "7 2.4" syn/abc_nf.script) & wait
