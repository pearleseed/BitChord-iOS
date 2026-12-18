#ifndef BITCHORD_AUDIODSP_ATOMICS_H
#define BITCHORD_AUDIODSP_ATOMICS_H

#include <stdbool.h>
#include <stdint.h>

typedef struct BitchordAtomicI64 *BitchordAtomicI64Ref;

BitchordAtomicI64Ref bitchord_atomic_i64_create(int64_t initial);
void bitchord_atomic_i64_destroy(BitchordAtomicI64Ref ref);
int64_t bitchord_atomic_i64_load(BitchordAtomicI64Ref ref);
void bitchord_atomic_i64_store(BitchordAtomicI64Ref ref, int64_t value);
int64_t bitchord_atomic_i64_exchange(BitchordAtomicI64Ref ref, int64_t value);
bool bitchord_atomic_i64_cas(BitchordAtomicI64Ref ref, int64_t expected, int64_t desired);
int64_t bitchord_atomic_i64_fetch_add(BitchordAtomicI64Ref ref, int64_t delta);

// Publish one retained context across a framework callback boundary.
void *bitchord_context_publish(void *context);
void *bitchord_context_acquire(void *storage);
void bitchord_context_destroy(void *storage);

#endif
