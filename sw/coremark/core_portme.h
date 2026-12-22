// CoreMark 的移植层。src/ 里是官方源码，一个字没改。
#ifndef CORE_PORTME_H
#define CORE_PORTME_H
#include <stdint.h>
#include <stddef.h>
#define HAS_FLOAT 0
#define HAS_TIME_H 0
#define USE_CLOCK 0
#define HAS_STDIO 0
#define HAS_PRINTF 0
#define COMPILER_VERSION "GCC " __VERSION__
#ifndef COMPILER_FLAGS
#define COMPILER_FLAGS "see tools/build_sw.py"
#endif
#define MEM_LOCATION "STATIC"
typedef int16_t ee_s16; typedef uint16_t ee_u16; typedef int32_t ee_s32; typedef float ee_f32;
typedef uint8_t ee_u8; typedef uint32_t ee_u32; typedef uintptr_t ee_ptr_int; typedef size_t ee_size_t;
#define align_mem(x) (void *)(4 + (((ee_ptr_int)(x)-1) & ~3))
#define CORETIMETYPE uint64_t
typedef uint64_t CORE_TICKS;
#define SEED_METHOD SEED_VOLATILE
#define MEM_METHOD MEM_STATIC
#define MULTITHREAD 1
#define USE_PTHREAD 0
#define USE_FORK 0
#define USE_SOCKET 0
#define MAIN_HAS_NOARGC 1
#define MAIN_HAS_NORETURN 0
extern ee_u32 default_num_contexts;
typedef struct CORE_PORTABLE_S { ee_u8 portable_id; } core_portable;
void portable_init(core_portable *p, int *argc, char *argv[]);
void portable_fini(core_portable *p);
#if !defined(PROFILE_RUN) && !defined(PERFORMANCE_RUN) && !defined(VALIDATION_RUN)
#define PERFORMANCE_RUN 1
#endif
int printf_(const char *fmt, ...);
#define ee_printf printf_
#endif
