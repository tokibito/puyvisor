/* Runs one VM with Virtualization.framework, for as long as the standard input is open.
 *
 *   puyvisor-vz --check
 *   puyvisor-vz CPUS MEMORY-MIB DISK SEED NVRAM MAC CONSOLE
 *
 * DISK is raw, SEED a read-only image, NVRAM is made when it is not there, and what the guest writes
 * to its serial port goes to the end of CONSOLE. Says `running` on the standard output once the
 * machine runs. Takes the lines `stop` (the power button) and `kill` on the standard input; its end
 * is a `kill`, so that the VM never outlives puyvisor. The exit code is 0 when the guest or `kill`
 * ended the machine, else 1 with the reason on the standard error.
 *
 * It needs the entitlement com.apple.security.virtualization. */
#import <Foundation/Foundation.h>
#import <Virtualization/Virtualization.h>
#include <signal.h>
#include <stdio.h>
#include <unistd.h>

static void fail(NSString *text) {
  fprintf(stderr, "%s\n", text.UTF8String);
  exit(1);
}

static NSString *text_of(NSError *error) {
  NSString *reason = error.localizedFailureReason;
  return [NSString stringWithFormat:@"%@%@%@ (%@ %ld)", error.localizedDescription,
                                    reason ? @" " : @"", reason ?: @"", error.domain,
                                    (long)error.code];
}

@interface Watcher : NSObject <VZVirtualMachineDelegate>
@end

@implementation Watcher
- (void)guestDidStopVirtualMachine:(VZVirtualMachine *)machine {
  exit(0);
}
- (void)virtualMachine:(VZVirtualMachine *)machine didStopWithError:(NSError *)error {
  fail(text_of(error));
}
@end

static NSURL *url_of(NSString *path) { return [NSURL fileURLWithPath:path]; }

static VZStorageDeviceConfiguration *storage(NSString *path, BOOL readOnly) {
  NSError *error = nil;
  /* With the automatic caching, the disks of Linux guests get corrupted at times:
   * https://github.com/utmapp/UTM/pull/5919, https://github.com/lima-vm/lima/pull/2026 */
  VZDiskImageStorageDeviceAttachment *image = [[VZDiskImageStorageDeviceAttachment alloc]
              initWithURL:url_of(path)
                 readOnly:readOnly
              cachingMode:VZDiskImageCachingModeCached
      synchronizationMode:VZDiskImageSynchronizationModeFull
                    error:&error];
  if (!image) {
    fail([NSString stringWithFormat:@"%@: %@", path, text_of(error)]);
  }
  return [[VZVirtioBlockDeviceConfiguration alloc] initWithAttachment:image];
}

static VZVirtualMachineConfiguration *configure(NSArray<NSString *> *args) {
  NSError *error = nil;
  VZVirtualMachineConfiguration *v = [VZVirtualMachineConfiguration new];
  v.CPUCount = (NSUInteger)args[0].integerValue;
  v.memorySize = (uint64_t)args[1].longLongValue << 20;
  v.platform = [[VZGenericPlatformConfiguration alloc] init];

  /* Kept from one start to the next: an installed system registers its boot entry there */
  NSString *nvram = args[4];
  VZEFIBootLoader *boot = [[VZEFIBootLoader alloc] init];
  boot.variableStore =
      [NSFileManager.defaultManager fileExistsAtPath:nvram]
          ? [[VZEFIVariableStore alloc] initWithURL:url_of(nvram)]
          : [[VZEFIVariableStore alloc] initCreatingVariableStoreAtURL:url_of(nvram)
                                                               options:0
                                                                 error:&error];
  if (!boot.variableStore) {
    fail([NSString stringWithFormat:@"%@: %@", nvram, text_of(error)]);
  }
  v.bootLoader = boot;
  v.storageDevices = @[ storage(args[2], NO), storage(args[3], YES) ];

  VZVirtioNetworkDeviceConfiguration *net = [[VZVirtioNetworkDeviceConfiguration alloc] init];
  net.attachment = [[VZNATNetworkDeviceAttachment alloc] init];
  VZMACAddress *mac = [[VZMACAddress alloc] initWithString:args[5]];
  if (!mac) {
    fail([@"not a MAC address: " stringByAppendingString:args[5]]);
  }
  net.MACAddress = mac;
  v.networkDevices = @[ net ];

  NSFileHandle *console = [NSFileHandle fileHandleForWritingAtPath:args[6]];
  if (!console) {
    fail([@"cannot write " stringByAppendingString:args[6]]);
  }
  [console seekToEndOfFile];
  VZVirtioConsoleDeviceSerialPortConfiguration *serial =
      [[VZVirtioConsoleDeviceSerialPortConfiguration alloc] init];
  serial.attachment = [[VZFileHandleSerialPortAttachment alloc] initWithFileHandleForReading:nil
                                                                        fileHandleForWriting:console];
  v.serialPorts = @[ serial ];
  v.entropyDevices = @[ [[VZVirtioEntropyDeviceConfiguration alloc] init] ];
  if (![v validateWithError:&error]) {
    fail(text_of(error));
  }
  return v;
}

static void kill_machine(VZVirtualMachine *machine) {
  if (!machine.canStop) {
    exit(0);
  }
  [machine stopWithCompletionHandler:^(NSError *error) { exit(0); }];
}

/* Every use of the machine is on the main queue. */
static void command(VZVirtualMachine *machine, NSString *line) {
  @try {
    if ([line isEqualToString:@"stop"]) {
      NSError *error = nil;
      if (![machine requestStopWithError:&error]) {
        fprintf(stderr, "stop: %s\n", text_of(error).UTF8String);
      }
    } else if ([line isEqualToString:@"kill"]) {
      kill_machine(machine);
    }
  } @catch (NSException *e) {
    fprintf(stderr, "%s: %s\n", line.UTF8String, e.reason.UTF8String);
  }
}

int main(int argc, char **argv) {
  @autoreleasepool {
    NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
    args = [args subarrayWithRange:NSMakeRange(1, args.count - 1)];
    if (args.count == 1 && [args[0] isEqualToString:@"--check"]) {
      if (!VZVirtualMachine.isSupported) {
        fail(@"this Mac cannot run VMs");
      }
      puts("ok");
      return 0;
    }
    if (args.count != 7) {
      fail(@"usage: puyvisor-vz CPUS MEMORY-MIB DISK SEED NVRAM MAC CONSOLE");
    }
    /* Only puyvisor decides when the machine ends */
    signal(SIGINT, SIG_IGN);
    signal(SIGHUP, SIG_IGN);
    signal(SIGTERM, SIG_IGN);
    signal(SIGPIPE, SIG_IGN);

    static Watcher *watcher;
    static VZVirtualMachine *machine;
    @try {
      machine = [[VZVirtualMachine alloc] initWithConfiguration:configure(args)];
      watcher = [Watcher new];
      machine.delegate = watcher;
      [machine startWithCompletionHandler:^(NSError *error) {
        if (error) {
          fail(text_of(error));
        }
        puts("running");
        fflush(stdout);
      }];
    } @catch (NSException *e) {
      fail([NSString stringWithFormat:@"%@: %@", e.name, e.reason]);
    }

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
      char line[64];
      while (fgets(line, sizeof(line), stdin)) {
        NSString *text = [@(line) stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
        dispatch_async(dispatch_get_main_queue(), ^{ command(machine, text); });
      }
      dispatch_async(dispatch_get_main_queue(), ^{ command(machine, @"kill"); });
      /* If the framework hangs */
      sleep(10);
      exit(0);
    });
    dispatch_main();
  }
}
