/* The C ABI of Puy on one side, backend.h on the other. Nothing here knows Objective-C. */
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#include "backend.h"
#include "fingerprint.h"
#include "puy_extension.h"

static const PuyCore *core;
static atomic_int live;

typedef struct Event {
  struct Event *next;
  char *text;
} Event;

/* One call of WaitEvent. */
typedef struct EventWait {
  struct Machine *machine;
  PuyCompletion *completion;
  int superseded; /* under the lock of the machine */
} EventWait;

typedef struct Machine {
  atomic_int users;
  void *vm;
  pthread_mutex_t lock;
  Event *first, **last;
  int gone;
  EventWait *waiter;
} Machine;

static void machine_unref(void *data) {
  Machine *m = data;
  if (atomic_fetch_sub(&m->users, 1) != 1) {
    return;
  }
  while (m->first != 0) {
    Event *e = m->first;
    m->first = e->next;
    free(e->text);
    free(e);
  }
  pthread_mutex_destroy(&m->lock);
  free(m);
  atomic_fetch_sub(&live, 1);
}

/* Any thread: queues the event, and wakes the task in WaitEvent. */
static void on_event(void *ctx, const char *text) {
  Machine *m = ctx;
  EventWait *waiter;
  pthread_mutex_lock(&m->lock);
  if (text != 0) {
    Event *e = malloc(sizeof(Event));
    e->next = 0;
    e->text = strdup(text);
    *m->last = e;
    m->last = &e->next;
  } else {
    m->gone = 1;
  }
  waiter = m->waiter;
  m->waiter = 0;
  pthread_mutex_unlock(&m->lock);
  if (waiter != 0) {
    puy_completion_done(waiter->completion);
  }
  if (text == 0) {
    machine_unref(m);
  }
}

static PuyStatus raise_text(PuyResult *result, const char *text) {
  PuyStr class_name = PUY_STR("EVzError");
  PuyStr message = {text, strlen(text)};
  return puy_raise(core, result, class_name, message);
}

/* A string argument as UTF-8 with a NUL, from malloc. */
static char *text_of(const PuyValue *v) {
  uint64_t n = v->kind == PUY_UTF16 ? core->utf16_to_utf8(v->u.units, v->aux, 0, 0) : v->aux;
  char *s = malloc(n + 1);
  if (v->kind == PUY_UTF16) {
    core->utf16_to_utf8(v->u.units, v->aux, s, n);
  } else if (n != 0) {
    memcpy(s, v->u.text, n);
  }
  s[n] = 0;
  return s;
}

#define FUNCTION(name)                                                                       \
  static PuyStatus name(PuyIsolate *isolate, const PuyValue *args, uint32_t count,            \
                        PuyResult *result)
#define UNUSED (void)isolate, (void)args, (void)count, (void)result

static PuyStatus give(PuyResult *result, PuyValue v) {
  core->result_value(result, &v);
  return PUY_OK;
}

FUNCTION(create) {
  char *s[4], *error = 0;
  Config config;
  Machine *m = calloc(1, sizeof(Machine));
  PuyStatus status;
  UNUSED;
  for (int i = 0; i < 4; i++) {
    s[i] = text_of(&args[i]);
  }
  config.kernel = s[0];
  config.initrd = s[1];
  config.disk = s[2];
  config.nvram = s[3];
  config.cpus = (int)args[4].u.i;
  config.memory_mib = (int)args[5].u.i;
  atomic_init(&m->users, 1); /* the backend's, let go of by the last event */
  pthread_mutex_init(&m->lock, 0);
  m->last = &m->first;
  atomic_fetch_add(&live, 1);
  m->vm = vm_create(&config, on_event, m, &error);
  for (int i = 0; i < 4; i++) {
    free(s[i]);
  }
  if (m->vm == 0) {
    status = raise_text(result, error);
    free(error);
    machine_unref(m);
    return status;
  }
  return give(result, puy_new_object(PUY_CLASS(0, 0), m));
}

static void machine_release(PuyIsolate *isolate, void *object) {
  (void)isolate;
  vm_free(((Machine *)object)->vm);
}

/* ---- Operations with a completion handler ---- */

typedef struct Op {
  PuyCompletion *completion;
  char *error;
} Op;

static PuyStatus op_finish(PuyIsolate *isolate, void *data, PuyResult *result) {
  Op *op = data;
  (void)isolate;
  return op->error != 0 ? raise_text(result, op->error) : PUY_OK;
}

static void op_free(void *data) {
  Op *op = data;
  free(op->error);
  free(op);
}

static void op_done(void *ctx, char *error) {
  Op *op = ctx;
  op->error = error;
  puy_completion_done(op->completion);
}

static PuyStatus operate(const PuyValue *args, PuyResult *result,
                         void (*start)(void *vm, DoneFn done, void *ctx)) {
  Machine *m = args[0].u.object;
  Op *op = calloc(1, sizeof(Op));
  PuyCompletion *c = puy_completion_new(core, op, op_finish, op_free);
  PuyWait wait = puy_completion_wait(c);
  op->completion = c;
  core->result_wait(result, &wait);
  start(m->vm, op_done, op);
  return PUY_PENDING;
}

FUNCTION(start) { UNUSED; return operate(args, result, vm_start); }
FUNCTION(request_stop) { UNUSED; return operate(args, result, vm_request_stop); }
FUNCTION(stop) { UNUSED; return operate(args, result, vm_stop); }

FUNCTION(state) {
  UNUSED;
  return give(result, puy_int(vm_state(((Machine *)args[0].u.object)->vm)));
}

/* ---- Events ---- */

static void event_wait_free(void *data) {
  machine_unref(((EventWait *)data)->machine);
  free(data);
}

/* Takes the event on the thread of the isolate, so that a wait given up loses none. */
static PuyStatus event_finish(PuyIsolate *isolate, void *data, PuyResult *result) {
  EventWait *w = data;
  Machine *m = w->machine;
  Event *e = 0;
  PuyValue v;
  int gone;
  (void)isolate;
  pthread_mutex_lock(&m->lock);
  gone = m->gone && !w->superseded;
  if (!w->superseded) {
    e = m->first;
  }
  if (e != 0) {
    m->first = e->next;
    if (m->first == 0) {
      m->last = &m->first;
    }
  }
  pthread_mutex_unlock(&m->lock);
  if (e == 0) {
    /* Neither superseded nor gone: a later WaitEvent took the event this one was woken for */
    return gone ? give(result, puy_utf8("", 0))
                : raise_text(result, "another WaitEvent of this machine took over");
  }
  v = puy_utf8(e->text, strlen(e->text));
  core->result_value(result, &v);
  free(e->text);
  free(e);
  return PUY_OK;
}

FUNCTION(wait_event) {
  Machine *m = args[0].u.object;
  EventWait *w = calloc(1, sizeof(EventWait)), *old;
  PuyWait wait;
  int ready;
  UNUSED;
  atomic_fetch_add(&m->users, 1);
  w->machine = m;
  w->completion = puy_completion_new(core, w, event_finish, event_wait_free);
  wait = puy_completion_wait(w->completion);
  core->result_wait(result, &wait);
  pthread_mutex_lock(&m->lock);
  old = m->waiter;
  if (old != 0) {
    old->superseded = 1;
  }
  ready = m->first != 0 || m->gone;
  m->waiter = ready ? 0 : w;
  pthread_mutex_unlock(&m->lock);
  if (old != 0) {
    puy_completion_done(old->completion);
  }
  if (ready) {
    puy_completion_done(w->completion);
  }
  return PUY_PENDING;
}

FUNCTION(supported) { UNUSED; return give(result, puy_int(vm_supported())); }
FUNCTION(live_machines) { UNUSED; return give(result, puy_int(atomic_load(&live))); }

#define COUNT(array) ((uint32_t)(sizeof(array) / sizeof((array)[0])))

static const PuyTableUse TABLES[] = {{PUY_STR(PUY_CORE_NAME), PUY_CORE_REVISION, 0}};
static const PuyFunctionDef FUNCTIONS[] = {
    {PUY_STR("TVzMachine.Create"), create, 0, PUY_CANCEL_DROP},
    {PUY_STR("TVzMachine.Start"), start, PUY_SUSPENDS, PUY_CANCEL_COMPLETE},
    {PUY_STR("TVzMachine.RequestStop"), request_stop, PUY_SUSPENDS, PUY_CANCEL_COMPLETE},
    {PUY_STR("TVzMachine.Stop"), stop, PUY_SUSPENDS, PUY_CANCEL_COMPLETE},
    {PUY_STR("TVzMachine.State"), state, 0, PUY_CANCEL_DROP},
    {PUY_STR("TVzMachine.WaitEvent"), wait_event, PUY_SUSPENDS | PUY_UNWATCHED, PUY_CANCEL_DROP},
    {PUY_STR("VzSupported"), supported, 0, PUY_CANCEL_DROP},
    {PUY_STR("VzLiveMachines"), live_machines, 0, PUY_CANCEL_DROP},
};
static const PuyClassDef CLASSES[] = {{PUY_STR("TVzMachine"), machine_release, 0, 0}};
static const PuyUnit UNITS[] = {{PUY_STR("Puyvisor.Vz"), {0, 0}, UNIT_FINGERPRINT, FUNCTIONS,
                                 CLASSES, 0, COUNT(FUNCTIONS), COUNT(CLASSES), 0, 0}};
static const PuyExtension EXTENSION = {
    (uint32_t)sizeof(PuyExtension), (uint32_t)sizeof(PuyTableUse), TABLES, COUNT(TABLES),
    COUNT(UNITS), UNITS, (uint32_t)sizeof(PuyUnit), (uint32_t)sizeof(PuyFunctionDef),
    (uint32_t)sizeof(PuyClassDef), 0, 0, 0};

const PuyExtension *puy_extension_v0(const PuyRuntime *runtime) {
  PuyStr name = PUY_STR(PUY_CORE_NAME);
  core = (const PuyCore *)runtime->table(runtime, &name, PUY_CORE_REVISION);
  return &EXTENSION;
}
