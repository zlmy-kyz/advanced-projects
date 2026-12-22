/* 程序放在 RAM 开头；RAM 最顶上 4KB 留给串口下载程序（bootloader），栈从它下面往下长 */
OUTPUT_ARCH(riscv)
ENTRY(_start)
MEMORY { RAM (rwx) : ORIGIN = 0x80000000, LENGTH = 252K }
SECTIONS {
  .text : ALIGN(16) { *(.text.start) *(.text.hot*) *(.text .text.*) } > RAM
  .rodata : ALIGN(16) { *(.rodata .rodata.* .srodata .srodata.*) } > RAM
  .tohost : ALIGN(64) { *(.tohost) } > RAM
  .data : ALIGN(16) { *(.data .data.*) __global_pointer$ = . + 0x800; *(.sdata .sdata.*) . = ALIGN(4); } > RAM
  .bss (NOLOAD) : ALIGN(16) { __bss_start = .; *(.sbss .sbss.* .bss .bss.* COMMON) . = ALIGN(16); __bss_end = .; } > RAM
  _end = .;
  __stack_top = ORIGIN(RAM) + LENGTH(RAM);
  /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) *(.riscv.attributes) }
}
