#include "AudioDSPAtomics.h"
#include <stdatomic.h>
#include <stdlib.h>

struct BitchordAtomicI64 {
    _Atomic(int64_t) value;
};

BitchordAtomicI64Ref bitchord_atomic_i64_create(int64_t initial) {
    struct BitchordAtomicI64 *cell = malloc(sizeof(struct BitchordAtomicI64));
    atomic_init(&cell->value, initial);
    return cell;
}

void bitchord_atomic_i64_destroy(BitchordAtomicI64Ref ref) {
    free(ref);
}

int64_t bitchord_atomic_i64_load(BitchordAtomicI64Ref ref) {
    return atomic_load_explicit(&ref->value, memory_order_seq_cst);
}

void bitchord_atomic_i64_store(BitchordAtomicI64Ref ref, int64_t value) {
    atomic_store_explicit(&ref->value, value, memory_order_seq_cst);
}

int64_t bitchord_atomic_i64_exchange(BitchordAtomicI64Ref ref, int64_t value) {
    return atomic_exchange_explicit(&ref->value, value, memory_order_seq_cst);
}

bool bitchord_atomic_i64_cas(BitchordAtomicI64Ref ref, int64_t expected, int64_t desired) {
    return atomic_compare_exchange_strong_explicit(
        &ref->value, &expected, desired, memory_order_seq_cst, memory_order_seq_cst);
}

int64_t bitchord_atomic_i64_fetch_add(BitchordAtomicI64Ref ref, int64_t delta) {
    return atomic_fetch_add_explicit(&ref->value, delta, memory_order_seq_cst);
}

typedef _Atomic(void *) ContextSlot;

void *bitchord_context_publish(void *context) {
    ContextSlot *slot = malloc(sizeof(*slot));
    if (slot) {
        atomic_init(slot, NULL);
        atomic_store_explicit(slot, context, memory_order_release);
    }
    return slot;
}

void *bitchord_context_acquire(void *storage) {
    return atomic_load_explicit((ContextSlot *)storage, memory_order_acquire);
}

void bitchord_context_destroy(void *storage) {
    free(storage);
}
