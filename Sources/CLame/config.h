/* Hand-maintained configuration for building LAME 4.0 as a SwiftPM C target
 * on Apple platforms. Mirrors what LAME's ./configure detects on macOS.
 * Only the macros the library sources actually test are listed here. */

#ifndef LAME_CONFIG_H
#define LAME_CONFIG_H

#define STDC_HEADERS 1
#define HAVE_STDINT_H 1
#define HAVE_INTTYPES_H 1
#define HAVE_ERRNO_H 1
#define HAVE_FCNTL_H 1
#define HAVE_LIMITS_H 1
#define HAVE_UNISTD_H 1
#define HAVE_STRCHR 1
#define HAVE_MEMCPY 1
#define HAVE_LONG_DOUBLE 1
#define PROTOTYPES 1

/* IEEE754 compatible machine */
#define TAKEHIRO_IEEE754_HACK 1
/* faster log implementation with less but enough precision */
#define USE_FAST_LOG 1

#define LAME_LIBRARY_BUILD 1

#define SIZEOF_SHORT 2
#define SIZEOF_INT 4
#define SIZEOF_LONG 8
#define SIZEOF_LONG_LONG 8
#define SIZEOF_FLOAT 4
#define SIZEOF_DOUBLE 8
#define SIZEOF_LONG_DOUBLE 8

#define PACKAGE "lame"
#define VERSION "4.0"

/* The macOS SDK does not provide these typedefs that LAME's sources expect. */
typedef float ieee754_float32_t;
typedef double ieee754_float64_t;
typedef long double ieee854_float80_t;

/* SwiftPM defines DEBUG in debug builds; LAME's own DEBUG tracing is not wanted. */
#ifdef DEBUG
#undef DEBUG
#endif

#endif /* LAME_CONFIG_H */
