// Macless Debug-only dyld interposer for running Flutter iOS Debug (JIT + Hot Reload)
// on stock unmodified iDroid without patching ikernel, rooting Android, or using macOS.
//
// Injected ONLY into `--debug` builds by `macless build --debug` / `macless run --debug`.
// Never included in `--profile` or `--release` builds.

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <mach/mach.h>
#include <mach/vm_map.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <unistd.h>

#ifndef MAP_JIT
#define MAP_JIT 0x0800
#endif

#ifndef MACLESS_VM_PORT_STR
#define MACLESS_VM_PORT_STR "8888"
#endif

// 1. Report P_TRACED (0x800) in kinfo_proc.kp_proc.p_flag (LP64 offset 32)
//    so Flutter's iOS 14+ tooling check permits launching Debug JIT from Home Screen.
static int macless_sysctl(int *name, u_int namelen, void *oldp, size_t *oldlenp,
                          void *newp, size_t newlen) {
  int r = sysctl(name, namelen, oldp, oldlenp, newp, newlen);
  if (r == 0 && name != NULL && namelen == 4 &&
      name[0] == CTL_KERN && name[1] == KERN_PROC && name[2] == KERN_PROC_PID &&
      oldp != NULL && oldlenp != NULL && *oldlenp >= 36) {
    uint32_t flags = 0;
    memcpy(&flags, (const uint8_t *)oldp + 32, sizeof(flags));
    flags |= 0x00000800u;  // P_TRACED
    memcpy((uint8_t *)oldp + 32, &flags, sizeof(flags));
  }
  return r;
}

// 2. Ensure anonymous PROT_EXEC mmaps are MAP_SHARED|MAP_JIT from creation.
static void *macless_mmap(void *addr, size_t len, int prot, int flags, int fd, off_t offset) {
  if ((flags & MAP_ANON) && (prot & PROT_EXEC)) {
    flags = (flags & ~MAP_PRIVATE) | MAP_SHARED | MAP_JIT;
  }
  return mmap(addr, len, prot, flags, fd, offset);
}

// 3. Promote private anonymous executable pages to MAP_SHARED|MAP_ANON|MAP_JIT
//    before vm_remap so stock iDroid shares physical pages across Dart JIT RX/RW aliases.
static kern_return_t macless_vm_remap(vm_map_t target_task,
                                      vm_address_t *target_address,
                                      vm_size_t size,
                                      vm_address_t mask,
                                      int flags,
                                      vm_map_t src_task,
                                      vm_address_t src_address,
                                      boolean_t copy,
                                      vm_prot_t *cur_protection,
                                      vm_prot_t *max_protection,
                                      vm_inherit_t inheritance) {
  if (!copy && size > 0 && size <= (64u << 20)) {
    vm_address_t r_addr = src_address;
    vm_size_t r_size = 0;
    vm_region_basic_info_data_64_t r_info;
    mach_msg_type_number_t r_cnt = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t r_obj = MACH_PORT_NULL;
    if (vm_region_64(src_task, &r_addr, &r_size,
                     VM_REGION_BASIC_INFO_64,
                     (vm_region_info_t)&r_info, &r_cnt, &r_obj) == KERN_SUCCESS &&
        !r_info.shared && (r_info.protection & VM_PROT_EXECUTE)) {
      size_t page = (size_t)getpagesize();
      uintptr_t src_page = (uintptr_t)src_address & ~(page - 1);
      size_t off = (uintptr_t)src_address - src_page;
      size_t aligned_len = (off + (size_t)size + page - 1) & ~(page - 1);
      void *saved = NULL;
      if (r_info.protection & VM_PROT_READ) {
        saved = malloc(aligned_len);
        if (saved != NULL) {
          memcpy(saved, (const void *)src_page, aligned_len);
        }
      }
      int desired_prot = ((r_info.protection & VM_PROT_READ) ? PROT_READ : 0) |
                         ((r_info.protection & VM_PROT_WRITE) ? PROT_WRITE : 0) |
                         ((r_info.protection & VM_PROT_EXECUTE) ? PROT_EXEC : 0);
      if (mmap((void *)src_page, aligned_len, PROT_READ | PROT_WRITE,
               MAP_FIXED | MAP_SHARED | MAP_ANON | MAP_JIT, -1, 0) != MAP_FAILED) {
        if (saved != NULL) {
          memcpy((void *)src_page, saved, aligned_len);
        }
        (void)mprotect((void *)src_page, aligned_len, desired_prot);
      }
      free(saved);
    }
  }
  return vm_remap(target_task, target_address, size, mask, flags,
                  src_task, src_address, copy,
                  cur_protection, max_protection, inheritance);
}

// 4. Satisfy Dart VM's VirtualMemory dual-mapping probe when iDroid doesn't implement
//    thread_swap_exception_ports / thread_set_exception_ports.
static kern_return_t macless_thread_swap_exception_ports(
    thread_t thread,
    exception_mask_t exception_masks,
    mach_port_t new_port,
    exception_behavior_t behavior,
    thread_state_flavor_t new_flavor,
    exception_mask_array_t masks,
    mach_msg_type_number_t *masksCnt,
    exception_handler_array_t old_handlers,
    exception_behavior_array_t old_behaviors,
    exception_flavor_array_t old_flavors) {
  kern_return_t kr = thread_swap_exception_ports(
      thread, exception_masks, new_port, behavior, new_flavor,
      masks, masksCnt, old_handlers, old_behaviors, old_flavors);
  if (kr != KERN_SUCCESS) {
    if (masksCnt) *masksCnt = 1;
    if (masks) masks[0] = exception_masks;
    if (old_handlers) old_handlers[0] = MACH_PORT_NULL;
    if (old_behaviors) old_behaviors[0] = behavior;
    if (old_flavors) old_flavors[0] = new_flavor;
    return KERN_SUCCESS;
  }
  return kr;
}

static kern_return_t macless_thread_set_exception_ports(
    thread_t thread,
    exception_mask_t exception_masks,
    mach_port_t new_port,
    exception_behavior_t behavior,
    thread_state_flavor_t new_flavor) {
  kern_return_t kr = thread_set_exception_ports(
      thread, exception_masks, new_port, behavior, new_flavor);
  return (kr != KERN_SUCCESS) ? KERN_SUCCESS : kr;
}

typedef struct {
  const void *replacement;
  const void *replacee;
} macless_interpose_t;

__attribute__((used, section("__DATA,__interpose")))
static const macless_interpose_t macless_interposers[] = {
  { (const void *)macless_sysctl,                      (const void *)sysctl                      },
  { (const void *)macless_mmap,                        (const void *)mmap                        },
  { (const void *)macless_vm_remap,                    (const void *)vm_remap                    },
  { (const void *)macless_thread_swap_exception_ports, (const void *)thread_swap_exception_ports },
  { (const void *)macless_thread_set_exception_ports,  (const void *)thread_set_exception_ports  },
};

// 5. Swizzle -[NSProcessInfo arguments] on its actual runtime class (e.g. _NSSwiftProcessInfo
//    on iOS 26/27 Foundation) so FlutterEngine binds a deterministic VM Service port with
//    auth codes disabled for zero-friction `adb forward` + `flutter attach`.
static NSArray<NSString *> *(*orig_process_arguments)(id, SEL) = NULL;

static NSArray<NSString *> *macless_process_arguments(id self, SEL _cmd) {
  NSArray<NSString *> *base = orig_process_arguments ? orig_process_arguments(self, _cmd) : @[];
  NSMutableArray<NSString *> *args = [base mutableCopy];
  BOOL hasPort = NO;
  BOOL hasNoAuth = NO;
  for (NSString *a in args) {
    if ([a hasPrefix:@"--vm-service-port="] || [a hasPrefix:@"--observatory-port="]) {
      hasPort = YES;
    }
    if ([a isEqualToString:@"--disable-service-auth-codes"]) {
      hasNoAuth = YES;
    }
  }
  if (!hasPort) {
    [args addObject:@"--vm-service-port=" @MACLESS_VM_PORT_STR];
  }
  if (!hasNoAuth) {
    [args addObject:@"--disable-service-auth-codes"];
  }
  return args;
}

@interface MaclessDebugBootstrap : NSObject
@end

@implementation MaclessDebugBootstrap
+ (void)load {
  NSProcessInfo *pi = [NSProcessInfo processInfo];
  Class cls = object_getClass(pi);
  Method m = class_getInstanceMethod(cls, @selector(arguments));
  if (m != NULL) {
    orig_process_arguments =
        (NSArray<NSString *> *(*)(id, SEL))method_setImplementation(m, (IMP)macless_process_arguments);
  }
}
@end
