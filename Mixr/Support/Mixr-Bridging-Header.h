// Lock-free atomic access for values shared with the real-time audio thread.
//
// Swift's `Synchronization.Atomic` needs macOS 15 and Mixr targets macOS 14.2, so these use the
// clang `__atomic` builtins (the same ones C11 <stdatomic.h> is built on). Relaxed ordering: each
// value is independent and the reader only needs some recent value, never ordering with other
// memory. They compile to plain loads/stores (and one atomic add) on arm64 and x86_64, with no
// locks, allocation or system calls, so they are safe on the IO thread.

#ifndef MIXR_BRIDGING_HEADER_H
#define MIXR_BRIDGING_HEADER_H

static inline float mixr_atomic_load_float(const float *value) {
    float result;
    __atomic_load(value, &result, __ATOMIC_RELAXED);
    return result;
}

static inline void mixr_atomic_store_float(float *value, float newValue) {
    __atomic_store(value, &newValue, __ATOMIC_RELAXED);
}

static inline long mixr_atomic_load_long(const long *value) {
    return __atomic_load_n(value, __ATOMIC_RELAXED);
}

static inline void mixr_atomic_increment_long(long *value) {
    __atomic_fetch_add(value, 1, __ATOMIC_RELAXED);
}

// The spectrum ring (`SpectrumRing`): the IO thread writes samples, then publishes the new count
// with release; the reader loads the count with acquire, so the samples before it are visible.
static inline long mixr_atomic_load_long_acquire(const long *value) {
    return __atomic_load_n(value, __ATOMIC_ACQUIRE);
}

static inline void mixr_atomic_store_long_release(long *value, long newValue) {
    __atomic_store_n(value, newValue, __ATOMIC_RELEASE);
}

#endif
