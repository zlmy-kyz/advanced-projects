#!/bin/bash
# go.sh name "T SKEW" [ABCS]  : synth then estimate
B=$(dirname "$0"); export ABCS=$3; set -- $1 $2; bash $B/synth.sh $1 && { mkdir -p $B/../out/$1; [ -f $B/../out/$1/macros.tcl ] || { [ -n "$MAC" ] && cp $B/../out/$MAC/macros.tcl $B/../out/$1/; }; bash $B/quick.sh $1 $2 $3 ${DIE:-2500}; }
