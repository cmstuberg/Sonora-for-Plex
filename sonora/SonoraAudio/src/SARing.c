#include "SARing.h"

#include <stdlib.h>
#include <string.h>
#include <libkern/OSAtomic.h>

int sa_ring_init(sa_ring *ring, uint32_t min_frames)
{
    uint32_t cap = 1024;
    while (cap < min_frames)
        cap <<= 1;
    memset(ring, 0, sizeof *ring);
    ring->buf = calloc((size_t)cap * 2, sizeof(float));
    if (!ring->buf)
        return -1;
    ring->cap = cap;
    return 0;
}

void sa_ring_free(sa_ring *ring)
{
    free(ring->buf);
    memset(ring, 0, sizeof *ring);
}

void sa_ring_reset(sa_ring *ring)
{
    ring->w = ring->r = 0;
    OSMemoryBarrier();
}

uint32_t sa_ring_space(const sa_ring *ring)
{
    return ring->cap - (ring->w - ring->r);
}

uint32_t sa_ring_avail(const sa_ring *ring)
{
    return ring->w - ring->r;
}

uint32_t sa_ring_write(sa_ring *ring, const float *src, uint32_t n)
{
    uint32_t space = ring->cap - (ring->w - ring->r);
    uint32_t mask = ring->cap - 1, at, first;
    if (n > space)
        n = space;
    if (!n)
        return 0;
    OSMemoryBarrier();                       /* see the reader's r before reusing space */
    at = ring->w & mask;
    first = ring->cap - at;
    if (first > n)
        first = n;
    memcpy(ring->buf + 2 * at, src, (size_t)first * 2 * sizeof(float));
    if (n > first)
        memcpy(ring->buf, src + 2 * first, (size_t)(n - first) * 2 * sizeof(float));
    OSMemoryBarrier();                       /* data before the new w */
    ring->w += n;
    return n;
}

uint32_t sa_ring_read(sa_ring *ring, float *dst, uint32_t n)
{
    uint32_t avail = ring->w - ring->r;
    uint32_t mask = ring->cap - 1, at, first;
    if (n > avail)
        n = avail;
    if (!n)
        return 0;
    OSMemoryBarrier();                       /* w before the data it covers */
    at = ring->r & mask;
    first = ring->cap - at;
    if (first > n)
        first = n;
    memcpy(dst, ring->buf + 2 * at, (size_t)first * 2 * sizeof(float));
    if (n > first)
        memcpy(dst + 2 * first, ring->buf, (size_t)(n - first) * 2 * sizeof(float));
    OSMemoryBarrier();                       /* finish reading before freeing space */
    ring->r += n;
    return n;
}
