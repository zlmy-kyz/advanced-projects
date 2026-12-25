# advanced-projects

从零写的 RISC-V SoC，跑在 PYNQ-Z2（xc7z020clg400-1）上：顺序三发射 CPU + UART + NICE 卷积协处理器。另有一份 130 nm 的流片版，从 RTL 一直做到版图（[见下面](#流片版从-rtl-到版图)）。

| | 三发（默认） | 双发 | 来源 |
|---|---:|---:|---|
| 频率 | **160 MHz**（WNS +0.012，WHS +0.032 ns） | 没重跑（旧版 105.3 MHz） | Vivado 2019.2 布线后 |
| **板上 CoreMark 总分** | **1181.4**（7.383 CoreMark/MHz，跑 16 秒） | 没测 | PYNQ-Z2 实测，GCC 13.2.0 |
| CoreMark/MHz | 7.36 | 6.52 | RTL 仿真，100 次迭代 |
| Sobel 320×240，协处理器比软件快 | 31.8 倍 | 36.0 倍 | RTL 仿真 |
| riscv-tests | 93 / 93 | 93 / 93 | RTL 仿真，跳过 3 项（见 docs/verification.md） |
| 面积（LUT / FF / BRAM / DSP） | 20,300 / 10,125 / 72 / 12 | 没重跑（旧版 19,748 / 7,297 / 72 / 8） | Vivado 2019.2 布线后，包括 SoC 和协处理器 |

板上六项测试（hello、echo、irq、ctest、sobel、coremark）跑了六遍，每遍全过，其中两遍是断电重开以后；自写 C 测试另外连跑 233 次，输出每次都对。报告在 [results/board_report.md](results/board_report.md)。

上一版是 100 MHz、750.8 分。频率提高 60%，板上 CoreMark/MHz 从 7.508 降到 7.383（−1.7%），总分高了 57%。用字节的程序降得多一些（软件 Sobel 的周期数多 14.5%）。改了什么、为什么，见 [docs/architecture.md](docs/architecture.md)。

## Sobel 边缘检测：软件和协处理器对比

![左：原图；中：软件算的；右：协处理器算的](results/sobel_board.png)

左边是原图（320×240），中间是软件算的，右边是协处理器算的。板上实测，阈值 150，两边的结果逐像素一样。

| | 周期 | 用时（160 MHz） |
|---|---:|---:|
| 软件 | 1,078,844 | 6.74 ms |
| 协处理器 | 38,673 | 0.242 ms |

协处理器快 27.9 倍。最上面表里的 31.8 倍用的是仿真里的另一张图，软件在那张图上更慢；板上跑那张图也是 31.8 倍。

## 流片版：从 RTL 到版图

同一个 CPU（RAM、乘法器、协处理器的卷积为流片改过），用开源工艺 IHP SG13G2（130 nm）和开源工具做了一遍后端：综合、布局布线、三角签核、GDSII。**没有流片，下面的数字来自工具检查和仿真。**

![流片版的最终版图](asic/results/chip.jpg)

| | 结果 |
|---|---|
| 配置 | 三发，64 KB RAM，带协处理器 |
| 频率（慢角 1.08 V / 125 °C） | **115.5 MHz**；算上 ±5% 片上偏差是 108.1 MHz |
| 芯片面积 | **5.57 mm²**（2360 × 2360 µm） |
| CoreMark/MHz | 6.96（布线后网表仿真，只跑了 12 轮、约 17 ms，不是正式成绩） |
| DRC、天线、密度 | 0 违规（PDK 自带的 KLayout 规则） |
| LVS | 一致（SRAM 按黑盒，只比引脚） |
| 功能 | 布线后网表和 RTL 已证明等价，网表仿真全部通过 |

不能直接送去流片：没有 IO 焊盘、静电保护和封环。完整的结果、限制和做法见 [asic/README.md](asic/README.md)，独立审查的报告在 [asic/REVIEW.md](asic/REVIEW.md)。

## 六个任务

任务路线图：

<img src="docs/tasks.png" alt="任务路线图：单周期 RV32I，任务 1 多级流水线，任务 2 串口和上板，任务 3 工具链和指令集验证，任务 4 NICE 接口和 Sobel 协处理器，任务 5 性能测试，任务 6 后端流程（选做）" width="620">

完成情况：

| 任务 | 内容 | 状态 | 在哪 |
|---|---|---|---|
| 1 | 自研流水线、RV32I 补齐、性能计数器 | 完成，另加 M、Zba/Zbb/Zbs | `rtl/core/` |
| 2 | 自研 UART、APB 总线、FIFO、中断 | 完成 | `rtl/soc/` |
| 2 | FPGA 综合、下板、回显、跑程序 | 三发 160 MHz 完成 | `fpga/`、`tools/rvtool.py` |
| 3 | 工具链、riscv-tests、自写 C 测试、逐字节比对 | 完成 | `scripts/`、`tests/`、`sw/ctest/` |
| 4 | NICE 四通道、itag 跟踪、Sobel | 完成。有一个限制：协处理器工作时，CPU 常常跟着等，不能同时干活（见 [docs/spec.md](docs/spec.md) 的"已知限制"） | `rtl/nice/` |
| 5 | 软硬件对比：加速比、周期数 | 完成，板上实测和仿真一致 | `sw/sobel/` |
| 5 | Fmax、LUT/FF/DSP/BRAM | 完成（双发没上过板） | `fpga/flow.tcl` 自动统计 |
| 6 | 后端（选做） | 完成，做到 GDSII，用的是 IHP 130 nm。没有流片 | `asic/` |

## 上板

1. 跳线：JP1 放 JTAG，J9 放 USB。USB 线接 J8（供电和 JTAG）。**插上网线**（另一头接路由器或电脑）：125MHz 时钟来自以太网芯片，不插网线时会周期性中断，板子每 2.6 秒复位一次。
2. USB 转 TTL 模块（**3.3V**）接 40 针树莓派接口：模块 RXD ← 37 脚，模块 TXD → 35 脚，GND ↔ 39 脚。不要接模块的 VCC，离 2、4 脚（5V）远一点。
3. 综合和下载（在仓库根目录，Vivado 要在 PATH 里）：
   ```bat
   fpga\build.bat
   vivado -mode batch -source fpga/program.tcl -tclargs build/vivado/w3_div50/top.bit
   ```
   不带参数就是三发 160 MHz，约 50 分钟，16 GB 内存的电脑能跑（布线时 Vivado 要 5 GB 以上，别同时开别的大程序）。想快点可以跑低频版：`fpga\build.bat 3 80 impl`，三个参数是发射宽度、`div8`（CPU 频率 = 8000 / div8 MHz）和流程（`close` 用时钟偏差收敛，`impl` 普通布局布线，十几分钟）。LED 跑马灯 = 下载程序在等电脑。
4. 跑全部板上测试，结果写进 `results/board_report.md`：
   ```bat
   pip install pyserial pillow
   python tools/rvtool.py ports
   python tools/rvtool.py -p COM5 all
   ```
   板子没反应就按 BTN0 复位。板上程序已经编好放在 `sw/prebuilt/`，不装 RISC-V 编译器也能跑。

## 仿真

需要 Linux 或 WSL：`apt install verilator gcc-riscv64-unknown-elf g++ make python3`。

```bash
scripts/regress.sh        # 全部回归，两种发射宽度，约 5 分钟
python3 scripts/mutate.py # 往 RTL 里故意塞错，检查测试抓不抓得到，约 15 分钟
sim/build_board.sh        # 整板仿真，带虚拟串口，rvtool.py 可以直接连
```

Vivado 自带的仿真器可以跑 `sim/tb_smoke.sv`（上电、握手），用 `fpga/project.tcl` 建的工程里已经设好。

## 文档

- [docs/spec.md](docs/spec.md)：规格、地址映射、NICE 指令、串口下载协议
- [docs/architecture.md](docs/architecture.md)：CPU 怎么工作，为什么选这个结构
- [docs/verification.md](docs/verification.md)：怎么验证的，没覆盖什么
- [asic/README.md](asic/README.md)：流片版的结果、限制和做法
- [CLAUDE.md](CLAUDE.md)：给 Claude Code 的交接，Vivado 部分照着它做

第三方代码：`tests/riscv-tests`（BSD）、`sw/coremark/src`（EEMBC CoreMark，未改动）。流片版用的 IHP PDK、单元库和 SRAM 不在仓库里。
