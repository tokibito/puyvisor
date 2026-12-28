/* What the glue asks of a hypervisor. Callbacks come on any thread. */
#ifndef BACKEND_H
#define BACKEND_H
#ifdef __cplusplus
extern "C" {
#endif
typedef struct Config {
  const char *kernel, *initrd, *disk, *nvram;
  int cpus, memory_mib;
} Config;
/* `error` is NULL, or a text from malloc that the callee frees */
typedef void (*DoneFn)(void *ctx, char *error);
/* `text` is NULL for the last event, after which `ctx` is not used again */
typedef void (*EventFn)(void *ctx, const char *text);

int vm_supported(void);
/* NULL and `*error` (from malloc) on failure, in which case `event` is never called */
void *vm_create(const Config *config, EventFn event, void *ctx, char **error);
void vm_start(void *vm, DoneFn done, void *ctx);
void vm_request_stop(void *vm, DoneFn done, void *ctx);
void vm_stop(void *vm, DoneFn done, void *ctx);
int vm_state(void *vm);
void vm_free(void *vm);
#ifdef __cplusplus
}
#endif
#endif
