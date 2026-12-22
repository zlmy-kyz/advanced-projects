# 板上测试结果

- 时间：2026-12-22 02:47
- CPU 时钟：100000000 Hz，发射宽度：3

| 测试 | 结果 |
|---|---|
| hello | 通过 |
| echo | 通过 |
| irq | 通过 |
| ctest | 通过 |
| sobel | 通过 |
| coremark | 通过 |

Sobel 320x240：软件 926379 拍，协处理器 40332 拍，加速 23.0 倍

- CoreMark/MHz：7.508
- CoreMark：750.8
- Iterations：11000
- Total time (secs)：14
- Compiler version：GCC 13.2.0
- Compiler flags：-march=rv32im_zicsr_zifencei_zba_zbb_zbs -O3 -funroll-all-loops -finline-limit=1000 -mtune=sifive-7-series -fno-tree-vrp -fgcse-sm -fgcse-las -fipa-pta --param=max-inline-insns-auto=200 --param=max-average-unrolled-insns=200 -fno-crossjumping -fno-tree-sink
- Per iteration：133189 cycles, 51699 branches, 1643 mispredicts, 7810 stall cycles, 5679 fetch-starved cycles
