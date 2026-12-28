/* Virtualization.framework behind backend.h. Every use of the machine is on its serial queue. */
#import <Foundation/Foundation.h>
#import <Virtualization/Virtualization.h>

#include "backend.h"

@interface PVMachine : NSObject <VZVirtualMachineDelegate> {
 @public
  dispatch_queue_t queue;
  VZVirtualMachine *vm;
  EventFn event;
  void *ctx;
}
@end

static char *text_of(NSError *error) {
  NSString *reason = error.localizedFailureReason;
  NSString *s = reason ? [NSString stringWithFormat:@"%@ %@", error.localizedDescription, reason]
                       : error.localizedDescription;
  return strdup([NSString stringWithFormat:@"%@ (%@ %ld)", s, error.domain, (long)error.code]
                    .UTF8String);
}

@implementation PVMachine
- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)object change:(NSDictionary *)change
                       context:(void *)context {
  event(ctx, [NSString stringWithFormat:@"state %ld", (long)vm.state].UTF8String);
}
- (void)guestDidStopVirtualMachine:(VZVirtualMachine *)machine {
  event(ctx, "guest stopped");
}
- (void)virtualMachine:(VZVirtualMachine *)machine didStopWithError:(NSError *)error {
  char *text = text_of(error);
  event(ctx, [NSString stringWithFormat:@"error %@", @(text)].UTF8String);
  free(text);
}
@end

int vm_supported(void) { return VZVirtualMachine.isSupported; }

static NSURL *url_of(const char *path) { return [NSURL fileURLWithPath:@(path)]; }

static VZVirtualMachineConfiguration *configure(const Config *c, NSError **error) {
  VZVirtualMachineConfiguration *v = [VZVirtualMachineConfiguration new];
  v.CPUCount = (NSUInteger)c->cpus;
  v.memorySize = (uint64_t)c->memory_mib << 20;
  v.platform = [[VZGenericPlatformConfiguration alloc] init];
  if (c->kernel[0]) {
    VZLinuxBootLoader *boot = [[VZLinuxBootLoader alloc] initWithKernelURL:url_of(c->kernel)];
    if (c->initrd[0]) {
      boot.initialRamdiskURL = url_of(c->initrd);
    }
    boot.commandLine = @"console=hvc0 panic=-1";
    v.bootLoader = boot;
  } else {
    VZEFIBootLoader *boot = [[VZEFIBootLoader alloc] init];
    /* Kept from one start to the next: an installed system registers its boot entry there */
    if ([NSFileManager.defaultManager fileExistsAtPath:@(c->nvram)]) {
      boot.variableStore = [[VZEFIVariableStore alloc] initWithURL:url_of(c->nvram)];
    } else {
      boot.variableStore =
          [[VZEFIVariableStore alloc] initCreatingVariableStoreAtURL:url_of(c->nvram)
                                                             options:0
                                                               error:error];
    }
    if (!boot.variableStore) {
      return nil;
    }
    v.bootLoader = boot;
  }
  if (c->disk[0]) {
    VZDiskImageStorageDeviceAttachment *disk =
        [[VZDiskImageStorageDeviceAttachment alloc] initWithURL:url_of(c->disk) readOnly:NO
                                                          error:error];
    if (!disk) {
      return nil;
    }
    v.storageDevices = @[ [[VZVirtioBlockDeviceConfiguration alloc] initWithAttachment:disk] ];
  }
  VZVirtioNetworkDeviceConfiguration *net = [[VZVirtioNetworkDeviceConfiguration alloc] init];
  net.attachment = [[VZNATNetworkDeviceAttachment alloc] init];
  v.networkDevices = @[ net ];
  v.entropyDevices = @[ [[VZVirtioEntropyDeviceConfiguration alloc] init] ];
  return [v validateWithError:error] ? v : nil;
}

void *vm_create(const Config *c, EventFn event, void *ctx, char **error) {
  @autoreleasepool {
    @try {
      NSError *failure = nil;
      VZVirtualMachineConfiguration *v = configure(c, &failure);
      if (!v) {
        *error = text_of(failure);
        return NULL;
      }
      PVMachine *m = [PVMachine new];
      m->event = event;
      m->ctx = ctx;
      m->queue = dispatch_queue_create("puyvisor.vm", DISPATCH_QUEUE_SERIAL);
      m->vm = [[VZVirtualMachine alloc] initWithConfiguration:v queue:m->queue];
      dispatch_sync(m->queue, ^{
        m->vm.delegate = m;
        [m->vm addObserver:m forKeyPath:@"state" options:0 context:NULL];
      });
      return (__bridge_retained void *)m;
    } @catch (NSException *e) {
      *error = strdup([NSString stringWithFormat:@"%@: %@", e.name, e.reason].UTF8String);
      return NULL;
    }
  }
}

/* An exception must not leave the block of a queue: it would end the process. */
static void guarded(DoneFn done, void *ctx, void (^body)(void)) {
  @try {
    body();
  } @catch (NSException *e) {
    done(ctx, strdup([NSString stringWithFormat:@"%@: %@", e.name, e.reason].UTF8String));
  }
}

void vm_start(void *vm, DoneFn done, void *ctx) {
  PVMachine *m = (__bridge PVMachine *)vm;
  dispatch_async(m->queue, ^{
    guarded(done, ctx, ^{
      [m->vm startWithCompletionHandler:^(NSError *e) { done(ctx, e ? text_of(e) : NULL); }];
    });
  });
}

void vm_request_stop(void *vm, DoneFn done, void *ctx) {
  PVMachine *m = (__bridge PVMachine *)vm;
  dispatch_async(m->queue, ^{
    guarded(done, ctx, ^{
      NSError *e = nil;
      done(ctx, [m->vm requestStopWithError:&e] ? NULL : text_of(e));
    });
  });
}

void vm_stop(void *vm, DoneFn done, void *ctx) {
  PVMachine *m = (__bridge PVMachine *)vm;
  dispatch_async(m->queue, ^{
    guarded(done, ctx, ^{
      [m->vm stopWithCompletionHandler:^(NSError *e) { done(ctx, e ? text_of(e) : NULL); }];
    });
  });
}

int vm_state(void *vm) {
  PVMachine *m = (__bridge PVMachine *)vm;
  __block NSInteger state;
  dispatch_sync(m->queue, ^{ state = m->vm.state; });
  return (int)state;
}

void vm_free(void *vm) {
  PVMachine *m = (__bridge_transfer PVMachine *)vm;
  dispatch_async(m->queue, ^{
    VZVirtualMachine *machine = m->vm;
    [machine removeObserver:m forKeyPath:@"state"];
    machine.delegate = nil;
    m->vm = nil;
    if (machine.canStop) {
      [machine stopWithCompletionHandler:^(NSError *e) {
        (void)machine;
        m->event(m->ctx, NULL);
      }];
    } else {
      m->event(m->ctx, NULL);
    }
  });
}
