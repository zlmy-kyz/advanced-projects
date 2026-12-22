// 串口下载程序。协议（小端，所有应答一个字节）：
//   电脑发  'P'                               → 板子回 'K'，用来确认连接
//   电脑发  'L' 地址(4) 长度(4) 数据… CRC32(4)  → 板子回 'K' 正确 / 'E' 校验错 / 'A' 地址不对
//   电脑发  'G' 地址(4)                        → 板子回 'K'，跳过去执行
//   电脑发  'R' 地址(4) 长度(4)                → 板子回 'K'，然后发数据和 CRC32(4)
#include "../common/soc.h"
static int  getb(void) { uint32_t d; while ((d = UART_DATA) >> 31) ; return d & 0xff; }
static void putb(int c) { while (UART_STATUS & 1) ; UART_DATA = c; }
static uint32_t get32(void) { uint32_t v = 0; for (int i = 0; i < 4; i++) v |= (uint32_t)getb() << (8 * i); return v; }
static void put32(uint32_t v) { for (int i = 0; i < 4; i++) putb(v >> (8 * i) & 0xff); }
static void puts1(const char *s) { while (*s) putb(*s++); }
static uint32_t crc8(uint32_t c, uint32_t d) {                 // 标准 CRC-32（zlib），一次半个字节
  static const uint32_t T[16] = {0x00000000, 0x1db71064, 0x3b6e20c8, 0x26d930ac, 0x76dc4190, 0x6b6b51f4, 0x4db26158, 0x5005713c,
                                 0xedb88320, 0xf00f9344, 0xd6d6a3e8, 0xcb61b38c, 0x9b64c2b0, 0x86d3d2d4, 0xa00ae278, 0xbdbdf21c};
  c ^= d; c = (c >> 4) ^ T[c & 15]; return (c >> 4) ^ T[c & 15];
}
static int in_ram(uint32_t a, uint32_t n) { return a >= 0x80000000u && a < 0x8003F000u && n <= 0x8003F000u - a; }
uint32_t main(void) {
  puts1("\r\nBOOT "); put32(SYS_ID);
  uint32_t led = 1, tick = 0;
  for (;;) {
    uint32_t d;
    while ((d = UART_DATA) >> 31) if (++tick >= 1000000) { tick = 0; led = led == 8 ? 1 : led << 1; GPIO_LED = led; }   // 等待时跑马灯
    switch (d & 0xff) {
      case 'P': putb('K'); break;
      case 'L': {
        uint32_t a = get32(), n = get32(), c = ~0u; int ok = in_ram(a, n);
        if (!ok) { putb('A'); break; }
        for (uint32_t i = 0; i < n; i++) { uint32_t b = getb(); *(volatile uint8_t *)(a + i) = b; c = crc8(c, b); }
        putb(get32() == ~c ? 'K' : 'E'); break; }
      case 'R': {
        uint32_t a = get32(), n = get32(), c = ~0u;
        if (!in_ram(a, n)) { putb('A'); break; }
        putb('K');
        for (uint32_t i = 0; i < n; i++) { uint32_t b = *(volatile uint8_t *)(a + i); putb(b); c = crc8(c, b); }
        put32(~c); break; }
      case 'G': {
        uint32_t a = get32();
        if (!in_ram(a, 4)) { putb('A'); break; }
        putb('K'); while (!(UART_STATUS & 2)) ;
        GPIO_LED = 0; return a; }
    }
  }
}
