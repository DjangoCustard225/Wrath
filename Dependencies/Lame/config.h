// What LAME's configure script finds on iOS, and on Linux for tests. Scripts/Prepare.py puts LAME's sources next to it.
#ifndef LAME_CONFIG_H
#define LAME_CONFIG_H
#define STDC_HEADERS 1
#define HAVE_ERRNO_H 1
#define HAVE_FCNTL_H 1
#define HAVE_INTTYPES_H 1
#define HAVE_LIMITS_H 1
#define HAVE_STDINT_H 1
#define HAVE_STDLIB_H 1
#define HAVE_STRING_H 1
#define HAVE_STRTOL 1
#define HAVE_UNISTD_H 1
#define TAKEHIRO_IEEE754_HACK 1
#define USE_FAST_LOG 1
#define LAME_LIBRARY_BUILD 1
#define PACKAGE "lame"
#define VERSION "4.1"
typedef float ieee754_float32_t;
typedef double ieee754_float64_t;
#define HAVE_IEEE754_FLOAT32_T 1
#define HAVE_IEEE754_FLOAT64_T 1
#if defined(__aarch64__)
#define HAVE_NEON_INTRINSICS 1
#endif
#endif
