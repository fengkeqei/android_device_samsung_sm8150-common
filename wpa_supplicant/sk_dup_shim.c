/*
 * Minimal OpenSSL STACK API shim for the Samsung wpa_supplicant blob.
 *
 * The blob was built against OpenSSL's sk_* helpers. A16's BoringSSL exports
 * sk_new_null/sk_num/sk_value/sk_push/sk_pop_free but not sk_dup, which the
 * supplicant calls when duplicating cipher/config stacks. Reimplement sk_dup
 * on top of the exported primitives and LD_PRELOAD it into the blob.
 *
 * Undefined symbols are resolved lazily from the global namespace, where the
 * blob's own libcrypto.so has already been loaded, so this library needs no
 * DT_NEEDED on libcrypto (which would not be visible to a vendor namespace
 * preload on its own).
 */
#include <stddef.h>

typedef struct stack_st stack_st;

extern stack_st *sk_new_null(void);
extern void *sk_value(const stack_st *sk, int idx);
extern int sk_num(const stack_st *sk);
extern int sk_push(stack_st *sk, void *p);
extern void sk_pop_free(stack_st *sk, void (*func)(void *));

void *sk_dup(const stack_st *sk);
void *sk_dup(const stack_st *sk) {
    int n = sk_num(sk);
    stack_st *dup = sk_new_null();
    if (dup == NULL) return NULL;

    for (int i = 0; i < n; i++) {
        if (sk_push(dup, sk_value(sk, i)) <= 0) {
            sk_pop_free(dup, NULL);
            return NULL;
        }
    }
    return dup;
}
