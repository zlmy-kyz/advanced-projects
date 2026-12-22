#include "coremark.h"
#include "../common/soc.h"
#if VALIDATION_RUN
volatile ee_s32 seed1_volatile = 0x3415, seed2_volatile = 0x3415, seed3_volatile = 0x66;
#endif
#if PERFORMANCE_RUN
volatile ee_s32 seed1_volatile = 0x0, seed2_volatile = 0x0, seed3_volatile = 0x66;
#endif
#if PROFILE_RUN
volatile ee_s32 seed1_volatile = 0x8, seed2_volatile = 0x8, seed3_volatile = 0x8;
#endif
volatile ee_s32 seed4_volatile = ITERATIONS;
volatile ee_s32 seed5_volatile = 0;
ee_u32 default_num_contexts = 1;

static uint64_t t0, t1, i0, i1;
void start_time(void) { i0 = rdinstret64(); t0 = rdcycle64(); }
void stop_time(void)  { t1 = rdcycle64(); i1 = rdinstret64(); }
CORE_TICKS get_time(void) { return t1 - t0; }
static uint32_t clk(void) { uint32_t h = SYS_CLKHZ; return h ? h : CLK_HZ; }
secs_ret time_in_secs(CORE_TICKS t) { return (secs_ret)(t / clk()); }

void portable_init(core_portable *p, int *argc, char *argv[]) { p->portable_id = 1; }

// 用 64 位整数把 CoreMark/MHz 算到小数点后 3 位：迭代次数 * 10^6 * 1000 / 周期数
extern volatile uint32_t tohost[];
void portable_fini(core_portable *p) {
  p->portable_id = 0;
  const core_results *res = (const core_results *)((const char *)p - offsetof(core_results, port));
  uint32_t cm_iterations = res->iterations;
  uint32_t cyc_hi = (uint32_t)((t1 - t0) >> 32), cyc = (uint32_t)(t1 - t0);
  uint64_t milli = (uint64_t)cm_iterations * 1000000000ull / (t1 - t0);
  uint64_t score = (uint64_t)cm_iterations * clk() * 10ull / (t1 - t0);
  uint64_t ipc   = (i1 - i0) * 1000ull / (t1 - t0);
  printf_("Cycles (hi,lo)   : %u, %u\n", cyc_hi, cyc);
  printf_("Clock (Hz)       : %u\n", clk());
  printf_("CoreMark/MHz     : %u.%03u\n", (uint32_t)(milli / 1000), (uint32_t)(milli % 1000));
  printf_("CoreMark         : %u.%u\n", (uint32_t)(score / 10), (uint32_t)(score % 10));
  printf_("IPC              : %u.%03u\n", (uint32_t)(ipc / 1000), (uint32_t)(ipc % 1000));
}
