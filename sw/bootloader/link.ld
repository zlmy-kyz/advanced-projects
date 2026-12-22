/* 串口下载程序：放在 RAM 最顶上 4KB */
OUTPUT_ARCH(riscv)
ENTRY(_start)
MEMORY { ROM (rwx) : ORIGIN = 0x8003F000, LENGTH = 4K }
SECTIONS {
  .text : { *(.text.start) *(.text .text.*) *(.rodata .rodata.* .srodata .srodata.*) *(.data .data.* .sdata .sdata.*) . = ALIGN(4); } > ROM
  .bss (NOLOAD) : { *(.sbss .sbss.* .bss .bss.* COMMON) } > ROM
  __boot_stack = ORIGIN(ROM) + LENGTH(ROM);
  ASSERT(SIZEOF(.text) <= 3584, "下载程序太大，要给栈留 512 字节")
  /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) *(.riscv.attributes) }
}
