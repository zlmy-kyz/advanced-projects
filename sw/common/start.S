# 启动代码：清 bss，设栈和全局指针，装好异常入口，进 main
    .section .text.start, "ax"
    .globl _start
_start:
    .option push
    .option norelax
    la    gp, __global_pointer$
    .option pop
    la    sp, __stack_top
    csrw  mie, x0
    la    t0, trap_entry
    csrw  mtvec, t0
    la    t0, __bss_start
    la    t1, __bss_end
1:  bgeu  t0, t1, 2f
    sw    x0, 0(t0)
    addi  t0, t0, 4
    j     1b
2:  li    a0, 0
    li    a1, 0
    call  main
    # main 返回：等串口发完；仿真里写 tohost 结束，板子上回到下载程序
    mv    s0, a0
    call  uart_flush
    mv    a0, s0
    slli  a0, a0, 1
    ori   a0, a0, 1
    la    t0, tohost
    sw    a0, 0(t0)
    fence
    j     sys_reboot

    .align 4
    .globl trap_entry
trap_entry:
    addi  sp, sp, -80
    sw ra, 0(sp);  sw t0, 4(sp);  sw t1, 8(sp);  sw t2, 12(sp)
    sw a0, 16(sp); sw a1, 20(sp); sw a2, 24(sp); sw a3, 28(sp)
    sw a4, 32(sp); sw a5, 36(sp); sw a6, 40(sp); sw a7, 44(sp)
    sw t3, 48(sp); sw t4, 52(sp); sw t5, 56(sp); sw t6, 60(sp)
    csrr  a0, mcause
    csrr  a1, mepc
    csrr  a2, mtval
    call  trap_handler
    csrw  mepc, a0
    lw ra, 0(sp);  lw t0, 4(sp);  lw t1, 8(sp);  lw t2, 12(sp)
    lw a0, 16(sp); lw a1, 20(sp); lw a2, 24(sp); lw a3, 28(sp)
    lw a4, 32(sp); lw a5, 36(sp); lw a6, 40(sp); lw a7, 44(sp)
    lw t3, 48(sp); lw t4, 52(sp); lw t5, 56(sp); lw t6, 60(sp)
    addi  sp, sp, 80
    mret

    .section .tohost, "aw", @progbits
    .align 6
    .globl tohost
tohost:   .word 0, 0
    .align 6
    .globl fromhost
fromhost: .word 0, 0
