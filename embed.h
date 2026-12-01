#ifndef BUN_EMBED_H
#define BUN_EMBED_H
#include <JavaScriptCore/JavaScript.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
JSGlobalContextRef bun_embed_create(int argc, const char* const* argv);
/* detach callbacks and release host context references before destroying on its owning thread. */
void bun_embed_destroy(void);

int bun_embed_run_entry(JSValueRef* exception);
void bun_embed_tick(void);
/* host callbacks reenter the vm before allocating through the typed-array api. */
void bun_embed_lock(JSContextRef context);
void bun_embed_unlock(JSContextRef context);
/* darwin: register on the main js thread; callback runs there and schedules a tick.
   notifications coalesce until tick. null unregisters before returning. */
void bun_embed_set_wakeup(void (*callback)(void*), void* user);
/* milliseconds until the next timer, zero for ready tasks, nan when idle.
   query on the js thread; it neither fires timers nor invokes javascript. */
double bun_embed_next_timeout(void);
/* reclaim free allocator pages on the idle JS thread. */
void bun_embed_collect_idle(void);
/* synchronously collect the JS heap and reclaim free pages on the JS thread. */
void bun_embed_collect_full(void);
/* each Worker's thread calls started once its global exists and before its entry runs, with the
   API lock held, so the host can install its globals. id names the worker's context for
   bun_embed_post. any thread; null clears. */
void bun_embed_set_worker_started(void (*started)(JSGlobalContextRef context, uint32_t id, void* user), void* user);
/* any thread. runs task exactly once: on the context's thread from its event loop with the API
   lock held, or with a null context, on any thread, when that context has ended or can no longer
   run script, so data can be released. */
void bun_embed_post(uint32_t id, void (*task)(JSGlobalContextRef context, void* data), void* data);
#ifdef __cplusplus
}
#endif
#endif
