// Test-only: counts heap allocations made on threads whose name starts with a prefix
// (Core Audio IO threads: "com.apple.audio.IOThread"). Plain C so the hook itself never allocates.
#ifndef ALLOC_PROBE_H
#define ALLOC_PROBE_H
#include <stdbool.h>
#include <stdint.h>

/// Installs the hook (via libmalloc's `malloc_logger`) and resets the counter. Returns false if unavailable.
bool alloc_probe_start(const char *_Nonnull threadNamePrefix);
/// Removes the hook and returns the number of allocations seen on matching threads.
int64_t alloc_probe_stop(void);
/// Up to 512 call stacks (return addresses) of the first matching allocations.
int alloc_probe_stack_count(void);
int alloc_probe_stack(int index, void *_Nullable *_Nonnull frames, int maxFrames);
#endif
