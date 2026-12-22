# 给 Claude Code 的交接

用中文和用户交流。先读 README.md，需要改 RTL 时再读 docs/architecture.md。

## 现在的状态

RTL、软件、仿真全部完成并通过。三发 100 MHz 已经在 Vivado 2019.2 里收敛（WNS 0.000，没有余量）并上板，六项测试全过，板上 7.508 CoreMark/MHz、750.8 分。**双发没在 Vivado 里跑过，也没上过板。** 接下来是提高频率。

仿真基准（改 RTL 以后不能变差）：三发 7.36、双发 6.52 CoreMark/MHz（`scripts/regress.sh` 里的 12 次迭代版本）；100 次迭代分别是 7.48 和 6.60。

## 第 1 步：综合

在仓库根目录：

```tcl
source fpga/flow.tcl
ap_synth 3 80
```

`ap_synth 宽度 div8`，CPU 频率 = 8000 / div8 MHz（80 → 100，96 → 83.3，72 → 111.1）。div8 用整数即可。

检查：
- 没有 critical warning，没有 latch、multi-driven。
- BRAM 约 70 个（64 个 RAM + 预测器）。明显少了，说明 RAM 变成了 LUT。
- 日志里 4 个 `boot_b*.mem` 都读到了。没读到的话，上电以后不会有下载程序。
- 开源工具的估计（只作参考）：三发约 2.5 万 LUT、0.8 万 FF，双发约 1.9 万 LUT、0.66 万 FF。

如果 Vivado 不支持某个写法，改写法，不要改功能，改完跑回归。

## 第 2 步：布局布线，找最高频率

```tcl
ap_impl Explore
ap_report
```

`ap_report` 自动往 `results/vivado_summary.csv` 加一行。通过标准：**WNS ≥ 0 且 WHS ≥ 0**。

1. 先跑 `w=3 div8=80`，看 `timing_worst100.rpt`。
2. 过了就减小 div8，没过就加大，找到能过的最小 div8。临界点附近换几种布局策略再试：`ExtraNetDelay_high`、`AltSpreadLogic_high`、`ExtraTimingOpt`。
3. 双发（`ap_synth 2 …`）也找一次最高频率，两行数据都留着。

用户的优先级是 CoreMark/MHz，所以默认交付三发。但要把两种的总分都告诉用户：三发 7.48 × 频率，双发 6.60 × 频率。双发频率高出 13% 以上时总分会反超，由用户决定用哪个。

### 时序不过时

预计最长的几类路径（来自开源综合的粗估，以 Vivado 为准）：

| 路径 | 说明 | 可以怎么改 | 代价 |
|---|---|---|---|
| E3 晚期 ALU 比较 → `rd3_v` → `pc0`、`hist0`、各级 valid | 分支改道 | 先看是不是扇出问题；再考虑把 E3 的改道打一拍 | 模型估计约 −1.2% IPC |
| RAM 输出 → 对齐 → 前递 → E1 / E3 操作数 | load 数据 | Pblock 让 RAM 靠近核 | 无 |
| 发射判断 `sr` / `win` → `issue` → `kiss` → 窗口 | 三个口串起来判断 | 双发会短一截 | |
| F2 `ins2` → 目标地址 → `ovr` → `pc0` | 前端改道 | 把 F2 改道打一拍 | 会掉 IPC，先用模型估 |

规则：
- 不要用 false path 或 multicycle 掩盖真实路径。现在的 false path 只有按键、开关、LED、串口引脚。
- 改 RTL 以后必须跑 `scripts/regress.sh`（要 Linux / WSL，需要 verilator 和 riscv64-unknown-elf-gcc）。跑不了就告诉用户，推到分支上让云端的 Claude 跑，不要没验证就合并。
- 每次改动记录：频率变化、CoreMark/MHz 变化。

## 第 3 步：下板

接线和跳线见 README。**下载和接线前先问用户板子接好没有。**

```tcl
ap_bit
ap_program
```

LED 跑马灯 = 正常。**要插网线**，不然 125MHz 时钟会周期性中断。没有跑马灯：
1. 按 BTN0 复位。
2. 125MHz 时钟来自网口 PHY，PHY 被按在复位时没有时钟。拔掉 SD 卡，JP1 放 JTAG，重新上电再下载。
3. 查 MMCM 的 LOCKED。

## 第 4 步：板上测试

```bash
pip install pyserial pillow
python tools/rvtool.py ports
python tools/rvtool.py -p COMx all
```

六项（hello、echo、irq、ctest、sobel、coremark）全过才算完成，报告在 `results/board_report.md`。

预期：板上 CoreMark/MHz 应该接近 7.48（RAM 是片上的，和频率无关）。差 1% 以上要查原因，不要直接填表。

- 串口乱码或校验错：先确认 GND 接了、TX/RX 没接反，再把波特率降到 115200（`ap_synth 3 80 115200`，`rvtool.py -b 115200`）。

## 第 5 步：收尾

- 把真实的频率、面积、CoreMark 总分、Sobel 结果填进 README 的表，注明 Vivado 版本。
- 提交 `results/` 里的 CSV、报告和 Sobel 图，不提交 `build/`。
- 没测到的写"没测"，不要用估计值代替。

## 改代码时注意

- `rtl/core/rv_pkg.sv` 是参数的唯一来源。FTQ 的项数（`2**PKTW`）必须大于 `FB_N` 加流水线里的指令数，否则 jalr 会判断错。
- 前端打拍时，`ftq` 里存的下一地址必须和实际取指一致。
- 信号要先声明再使用。Verilator 不检查这个，Vivado 会报错。`python scripts/yosys_check.py`（`pip install yowasp-yosys`）可以提前发现。
- 下载程序改了以后：`python tools/build_sw.py bootloader --install`，再 `python tools/mk_boot_mem.py`，然后重新综合。

## 之后的计划（现在不做）

sky130 版 CPU、启动 Linux。用户要求先把 FPGA 版做完。
