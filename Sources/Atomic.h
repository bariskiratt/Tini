#pragma once
#include <stdatomic.h>
#include <stdint.h>

// One UI producer, one audio consumer. Index 0 starts with the writer, 1 in
// transit, 2 with the reader. Only the owner can touch a slot's contents.
typedef struct { _Atomic(uint32_t) value; } TiniWord;
static inline void tini_init(TiniWord *w, uint32_t v) { atomic_init(&w->value,v); }
static inline uint32_t tini_read(TiniWord *w) { return atomic_load_explicit(&w->value,memory_order_acquire); }
static inline uint32_t tini_swap(TiniWord *w, uint32_t v) {
    return atomic_exchange_explicit(&w->value,v,memory_order_acq_rel);
}
static inline void tini_peak(TiniWord *w, uint32_t v) {
    uint32_t old = atomic_load_explicit(&w->value, memory_order_relaxed);
    // A failed swap means the meter consumed the old peak. There is only one producer.
    if (v > old && !atomic_compare_exchange_strong(&w->value,&old,v)) atomic_store(&w->value,v);
}
