#!/bin/bash
# asic/setup.sh 目标目录：拼出流片版的完整工作目录。这里只放和 FPGA 版不同的文件，其余的（测试、CoreMark、没改过的 RTL）从仓库里拷
# 后端脚本里写死了 /foss/designs/adv3-asic（容器里的路径），目标目录要能在容器里用这个路径看到
set -e; R=$(cd "$(dirname "$0")/.." && pwd); D=${1:?用法：asic/setup.sh 目标目录}; [ ! -e "$D" ] || { echo "$D 已经存在，没有动它"; exit 1; }
mkdir -p "$D"; D=$(cd "$D" && pwd); cd "$R"; cp -r model rtl scripts sim sw tests tools "$D"/
cd asic; cp -r eq gl mini model pnr rtl scripts sim sw syn tools README.md REVIEW.md "$D"/; echo "已经放到 $D"
