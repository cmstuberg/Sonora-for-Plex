/* SARing: a single-producer, single-consumer ring of interleaved stereo float frames.
 *
 * The decode thread writes, Core Audio's render thread reads. No locks and no
 * allocation after creation, so the render callback never blocks. Indices are frame
 * counters that wrap at 2^32; capacity is a power of two.
 */
#ifndef SA_RING_H
#define SA_RING_H

#include <stdint.h>

typedef struct sa_ring {
    float             *buf;      /* 2 * cap floats */
    uint32_t           cap;      /* frames, power of two */
    volatile uint32_t  w;        /* frames written (producer owns) */
    volatile uint32_t  r;        /* frames read (consumer owns) */
} sa_ring;

int      sa_ring_init(sa_ring *ring, uint32_t min_frames);
void     sa_ring_free(sa_ring *ring);
/* Only while neither side is running. */
void     sa_ring_reset(sa_ring *ring);

uint32_t sa_ring_space(const sa_ring *ring);     /* producer side */
uint32_t sa_ring_avail(const sa_ring *ring);     /* consumer side */
/* Copy in up to n frames; returns frames written. */
uint32_t sa_ring_write(sa_ring *ring, const float *src, uint32_t n);
/* Copy out up to n frames; returns frames read. */
uint32_t sa_ring_read(sa_ring *ring, float *dst, uint32_t n);

#endif
