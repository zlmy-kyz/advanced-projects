#!/bin/bash
# print pid $1 and all its descendants, children first
for c in $(ps -o pid= --ppid $1); do bash "$0" $c; done; echo $1
