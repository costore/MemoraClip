/* The host never simulates successful hardware protection. */
#include <errno.h>
#define HUK_KEYSLOT_MEXT 0
#define hw_unique_key_is_written(slot) false
#define hw_unique_key_derive_key(slot, d, ds, l, ls, k, ks) ((void)(l), -ENOTSUP)
