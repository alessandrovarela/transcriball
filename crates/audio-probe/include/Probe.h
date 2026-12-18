#include <stdint.h>
#include <stdbool.h>
typedef struct Queue Queue;
typedef struct {
    uint32_t frames;
    double sample_rate;
    uint64_t host_time;
    float peak;
    float rms;
} BlockInfo;
uint32_t tx_probe_abi_version(void);
Queue *tx_probe_queue_new(void);
bool tx_probe_push(Queue *, const float *, uint32_t frames, uint32_t stride, double rate, uint64_t host);
bool tx_probe_pop(Queue *, float *, uint32_t capacity, BlockInfo *);
uint64_t tx_probe_dropped(Queue *);
void tx_probe_queue_free(Queue *);
