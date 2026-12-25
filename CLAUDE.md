# 给 Claude Code 的交接

用中文和用户交流。先读 README.md，需要改 RTL 时再读 docs/architecture.md。

## 现在的状态

RTL、软件、仿真全部完成并通过。**最终频率定在 160 MHz（用户定的），三发已经在 Vivado 2019.2 里收敛（WNS +0.012，WHS +0.032）并上板，六项测试全过，板上 7.383 CoreMark/MHz、1181.4 分。** 双发没有用新 RTL 跑过 Vivado，也没上过板。

任务 6（流片版）也做完了，在 `asic/`：IHP 130 nm，三发 64 KB，慢角 115.5 MHz，做到 GDSII，没有流片。它的 RTL 是单独的一份，**改 `rtl/` 不会带到 `asic/rtl/`**。先读 `asic/README.md`。下面写的都是 FPGA 版。

仿真基准（改 RTL 以后不能变差）：三发 7.238、双发 6.426 CoreMark/MHz（`scripts/regress.sh` 里的 12 次迭代版本）；100 次迭代分别是 7.358 和 6.516。提频前是 7.362 / 6.525（12 次）、7.48 / 6.60（100 次），有意用 1.6% 换了 60% 的频率。

## 第 1 步：综合、布局布线

一条命令从头到码流（不带参数 = 三发 160 MHz，约 50 分钟；2026-12-23 从头重跑过，码流和上过板的逐字节一样）：

```bat
fpga\build.bat
```

或者在仓库根目录一步一步来：

```tcl
source fpga/flow.tcl
ap_synth 3 50
ap_close
ap_report
```

`ap_synth 宽度 div8`，CPU 频率 = 8000 / div8 MHz（50 → 160，80 → 100）。`ap_close` 用时钟偏差收敛，每一步记在 `build/vivado/w3_div50/close.log`；原理在 `fpga/skew.tcl` 开头和 `docs/architecture.md`。低频用 `ap_impl` 就行。`ap_report` 自动往 `results/vivado_summary.csv` 加一行。

检查：
- **WNS ≥ 0 且 WHS ≥ 0**，`exceptions.rpt` 里只有两条 false path（按键、开关、串口输入；LED、串口输出）。
- 日志里有一条 `Route 35-39 … did not meet timing`，说的是第一遍布线，后面还会接着优化，以 `timing_summary.rpt` 为准。
- 没有 latch、multi-driven。DRC 里 BUFG 接 BUFG 的警告（PLBUFGOPT-1）是有意的。
- 综合日志里 `was removed` 的，只能是流水线里没用到的字段和仿真跟踪信号。
- BRAM 72 个（64 个 RAM + 预测器）。明显少了，说明 RAM 变成了 LUT。
- 日志里 4 个 `boot_b*.mem` 都读到了。没读到的话，上电以后不会有下载程序。

## 第 2 步：改了 RTL 以后重新收敛

布局有随机性：RTL、策略、裕量稍微一变，结果能差 0.2 ns。同样的输入，结果是固定的。

1. `scripts/regress.sh` 先过。
2. `ap_synth 3 50`，再 `ap_close`。没过就看 `close.log`：
   - 布线前的 WNS 离 0 很远（差 0.1 以上）：多半是 `fpga/clock_groups.txt` 和新结构对不上，要按新的布局重算（文件开头写了怎么算），影响很大；
   - 布线前没问题，布线后掉下来：换别的布局，`ap_sweep {{ExtraPostPlacementOpt 0.125} {Explore 0.05} …}`。
3. 同几条路径总是过不了，就改 RTL。先看综合后这条路有几级：综合不知道我们会挪时钟，它觉得不紧的地方会拿级数换面积，用 `(* keep = "true" *)` 固定下来。
4. 过了以后跑 `ap_netsim`（半小时到一个半小时，看电脑忙不忙），确认网表的功能没错。
5. 实在差一点点，`ap_fmax` 可以不动布局布线，把频率降到刚好能过。

规则：
- 不要用 false path 或 multicycle 掩盖真实路径。现在的 false path 只有按键、开关、LED、串口引脚。
- 同一块 RAM 的两个口必须用同一级时钟。
- 改 RTL 以后必须跑 `scripts/regress.sh`（要 Linux / WSL，需要 verilator 和 riscv64-unknown-elf-gcc）。跑不了就告诉用户，推到分支上让云端的 Claude 跑，不要没验证就合并。
- 每次改动记录：频率变化、CoreMark/MHz 变化。
- 用户定的是 160 MHz，不要自己往更高压。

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

下载报 `End of startup status: LOW`（DONE 没拉高）：2026-12-23 头一次下 160 MHz 时出过。同一份布局布线，125 MHz 以上五次全失败，100 MHz 次次成功；过了几分钟，什么都没改，所有频率又都成功了，之后连下 18 次（含两次断电重开）没再出现。像是 USB 供电一时不够，但**没有证实**（芯片内部的电压读出来一直正常，5 V 那一路没测）。再遇到先重试；老是出现就换个 USB 口，或者改用外接电源。

## 第 4 步：板上测试

```bash
pip install pyserial pillow
python tools/rvtool.py ports
python tools/rvtool.py -p COMx all
```

六项（hello、echo、irq、ctest、sobel、coremark）全过才算完成，报告在 `results/board_report.md`。

预期：板上 7.38 CoreMark/MHz、1181 分（仿真是 7.36；RAM 是片上的，和频率无关）。差 1% 以上要查原因，不要直接填表。

- 串口乱码或校验错：先确认 GND 接了、TX/RX 没接反，再把波特率降到 115200（布完线的设计里 `ap_retarget 64 50 115200` 再 `ap_bit`，不用重新布线；`rvtool.py -b 115200`）。

## 第 5 步：收尾

- 把真实的频率、面积、CoreMark 总分、Sobel 结果填进 README 的表，注明 Vivado 版本。
- 提交 `results/` 里的 CSV、报告和 Sobel 图，不提交 `build/`。
- 没测到的写"没测"，不要用估计值代替。

## 改代码时注意

- `rtl/core/rv_pkg.sv` 是参数的唯一来源。FTQ 的项数（`2**PKTW`）必须大于 `FB_N` 加流水线里的指令数，否则 jalr 会判断错。
- 前端打拍时，`ftq` 里存的下一地址必须和实际取指一致。
- 信号要先声明再使用。Verilator 不检查这个，Vivado 有时报错，有时只给警告然后做错。`python scripts/check_rtl.py`（回归会先跑它）和 `python scripts/yosys_check.py`（`pip install yowasp-yosys`）可以提前发现。
- **`2'(int 表达式)` 是有符号的，不要直接当下标**，先赋给无符号的变量。真的出过事：`pq[2'(i + 2)]` 让综合把取指缓冲删了一半，仿真却全过（`docs/verification.md`）。
- `keep` 只加在不重复的信号上。加在同一个信号的几个别名上，综合会插一串缓冲。两处要用同一个函数、又各自要紧接一个 F7 时，得让它们用不同的输入副本，不然会被合并。
- 下次要重新布局布线时，顺手把 `core.sv` 的 `tmx` 改成比较全部 5 位寄存器编号。现在只比低 3 位，协处理器工作时 CPU 常常跟着等（`docs/spec.md` 的"已知限制"）。仿真里试过，两边同时干活从 7153 拍降到 5020 拍；这几条路径现在最少还剩 0.109 ns 余量。用户 2026-12-23 决定先不修，只在文档里写明。
- 下载程序改了以后：`python tools/build_sw.py bootloader --install`，再 `python tools/mk_boot_mem.py`，然后重新综合。

## 之后的计划（现在不做）

启动 Linux。流片版要真去流片，还缺 IO 焊盘、静电保护和封环。
