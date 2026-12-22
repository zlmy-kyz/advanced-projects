    .section .text.start, "ax"
    .globl _start
_start:
    csrw  mie, x0
    csrci mstatus, 8
    la    sp, __boot_stack
    la    t0, 1f
    csrw  mtvec, t0
    call  main
    # main 返回要跳去的地址
    fence.i
    jr    a0
    .align 2
1:  la    sp, __boot_stack        # 出了异常就重新开始
    j     _start
