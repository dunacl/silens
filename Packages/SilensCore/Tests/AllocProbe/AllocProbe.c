#include "AllocProbe.h"
#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <string.h>

typedef void (malloc_logger_t)(uint32_t type, uintptr_t arg1, uintptr_t arg2, uintptr_t arg3,
                               uintptr_t result, uint32_t num_hot_frames_to_skip);

// libmalloc's MallocStackLogging flags: allocation events carry the "alloc" bit (2).
#define LOGGER_ALLOC 2u

static _Atomic int64_t count;
static char prefix[64];
static size_t prefixLength;
static malloc_logger_t **slot;
static malloc_logger_t *previous;

static void hook(uint32_t type, uintptr_t a1, uintptr_t a2, uintptr_t a3, uintptr_t result, uint32_t skip) {
    (void)a1; (void)a2; (void)a3; (void)result; (void)skip;
    if (!(type & LOGGER_ALLOC)) return;
    char name[64];
    if (pthread_getname_np(pthread_self(), name, sizeof name) != 0) return;
    if (strncmp(name, prefix, prefixLength) == 0) atomic_fetch_add_explicit(&count, 1, memory_order_relaxed);
}

bool alloc_probe_start(const char *threadNamePrefix) {
    slot = (malloc_logger_t **)dlsym(RTLD_DEFAULT, "malloc_logger");
    if (!slot) return false;
    strlcpy(prefix, threadNamePrefix, sizeof prefix);
    prefixLength = strlen(prefix);
    atomic_store(&count, 0);
    previous = *slot;
    *slot = hook;
    return true;
}

int64_t alloc_probe_stop(void) {
    if (slot) *slot = previous;
    return atomic_load(&count);
}
