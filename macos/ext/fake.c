/* A machine that only pretends, to try the glue where there is no Virtualization.framework. */
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "backend.h"

typedef struct Fake { EventFn event; void *ctx; volatile int state; } Fake;
typedef struct Call { Fake *f; DoneFn done; void *ctx; int kind; } Call;

int vm_supported(void) { return 0; }
void *vm_create(const Config *c, EventFn event, void *ctx, char **error) {
  Fake *f;
  if (c->cpus < 1) { *error = strdup("fake: too few CPUs"); return 0; }
  f = calloc(1, sizeof(Fake));
  f->event = event; f->ctx = ctx; 
  return f;
}
static void to(Fake *f, int state) {
  char text[16];
  f->state = state;
  snprintf(text, sizeof(text), "state %d", state);
  f->event(f->ctx, text);
}
static void *work(void *data) {
  Call *c = data;
  Fake *f = c->f;
  usleep(100000);
  if (c->kind == 0 && f->state != 0) { c->done(c->ctx, strdup("fake: already started"));
  } else if (c->kind == 0) {
    to(f, 4); usleep(100000); to(f, 1); c->done(c->ctx, 0);
    usleep(1500000);
    if (f->state == 1) { to(f, 0); f->event(f->ctx, "guest stopped"); }
  } else if (c->kind == 1) { c->done(c->ctx, 0);
  } else if (c->kind == 2) {
    if (f->state != 1) c->done(c->ctx, strdup("fake: not running")); else { to(f, 0); c->done(c->ctx, 0); }
  } else { f->state = 0; sleep(2); f->event(f->ctx, 0); free(f); } /* after the guest thread */
  free(c);
  return 0;
}
static void run(Fake *f, DoneFn done, void *ctx, int kind) {
  Call *c = malloc(sizeof(Call));
  pthread_t t;
  c->f = f; c->done = done; c->ctx = ctx; c->kind = kind;
  pthread_create(&t, 0, work, c);
  pthread_detach(t);
}
void vm_start(void *vm, DoneFn done, void *ctx) { run(vm, done, ctx, 0); }
void vm_request_stop(void *vm, DoneFn done, void *ctx) { run(vm, done, ctx, 1); }
void vm_stop(void *vm, DoneFn done, void *ctx) { run(vm, done, ctx, 2); }
int vm_state(void *vm) { return ((Fake *)vm)->state; }
void vm_free(void *vm) { run(vm, 0, 0, 3); }
