# advanced-projects

从零写的 RISC-V SoC，跑在 PYNQ-Z2（xc7z020clg400-1）上：顺序三发射 CPU + UART + NICE 卷积协处理器。

| | 三发（默认） | 双发 | 来源 |
|---|---:|---:|---|
| CoreMark/MHz | **7.48** | 6.60 | RTL 仿真，100 次迭代 |
| Sobel 320×240，协处理器比软件快 | 26.7 倍 | 29.1 倍 | RTL 仿真 |
| riscv-tests | 93 / 93 | 93 / 93 | RTL 仿真，跳过 3 项（见 docs/verification.md） |
| 频率、面积、板上 CoreMark 总分 | 待测 | 待测 | 要在 Vivado 和板子上跑 |

**目前全部结果来自仿真。** CoreMark 官方要求至少跑 10 秒，所以正式成绩以板上结果为准。

## 六个任务

| 任务 | 内容 | 状态 | 在哪 |
|---|---|---|---|
| 1 | 自研流水线、RV32I 补齐、性能计数器 | 完成，另加 M、Zba/Zbb/Zbs | `rtl/core/` |
| 2 | 自研 UART、APB 总线、FIFO、中断 | RTL 和仿真完成 | `rtl/soc/` |
| 2 | FPGA 综合、下板、回显、跑程序 | **脚本写好，待跑** | `fpga/`、`tools/rvtool.py` |
| 3 | 工具链、riscv-tests、自写 C 测试、逐字节比对 | 完成 | `scripts/`、`tests/`、`sw/ctest/` |
| 4 | NICE 四通道、itag 跟踪、Sobel | 完成 | `rtl/nice/` |
| 5 | 软硬件对比：加速比、周期数 | 仿真完成，板上待测 | `sw/sobel/` |
| 5 | Fmax、LUT/FF/DSP/BRAM | **待跑** | `fpga/flow.tcl` 自动统计 |
| 6 | 后端（选做） | 没开始，FPGA 版通过以后单独定 sky130 版 | |

## 上板

1. 跳线：JP1 放 JTAG，J9 放 USB。USB 线接 J8（供电和 JTAG）。
2. USB 转 TTL 模块（**3.3V**）接 Pmod A：模块 RXD ← 1 脚，模块 TXD → 2 脚，GND ↔ 5 脚。不要接模块的 VCC。
3. 综合和下载（在仓库根目录，Vivado 要在 PATH 里）：
   ```bat
   fpga\build.bat 3 80
   vivado -mode batch -source fpga/program.tcl -tclargs build/vivado/w3_div80/top.bit
   ```
   两个参数是发射宽度和 `div8`，CPU 频率 = 8000 / div8 MHz。LED 跑马灯 = 下载程序在等电脑。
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
python3 scripts/mutate.py # 故意塞错，检查测试抓不抓得到
sim/build_board.sh        # 整板仿真，带虚拟串口，rvtool.py 可以直接连
```

Vivado 自带的仿真器可以跑 `sim/tb_smoke.sv`（上电、握手），用 `fpga/project.tcl` 建的工程里已经设好。

## 文档

- [docs/spec.md](docs/spec.md)：规格、地址映射、NICE 指令、串口下载协议
- [docs/architecture.md](docs/architecture.md)：CPU 怎么工作，为什么选这个结构
- [docs/verification.md](docs/verification.md)：怎么验证的，没覆盖什么
- [CLAUDE.md](CLAUDE.md)：给 Claude Code 的交接，Vivado 部分照着它做

第三方代码：`tests/riscv-tests`（BSD）、`sw/coremark/src`（EEMBC CoreMark，未改动）。
