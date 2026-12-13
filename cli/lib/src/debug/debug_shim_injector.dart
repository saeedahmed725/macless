import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../core/process_runner.dart';
import 'ipa_packager.dart';
import 'macho_injector.dart';

/// Result of injecting `libMaclessDebugShim.dylib` into an unsigned Flutter Debug bundle.
final class DebugShimResult {
  const DebugShimResult({
    required this.ok,
    required this.message,
    this.ipaPath,
    this.vmServicePort = DebugShimInjector.defaultVmServicePort,
  });

  final bool ok;
  final String message;
  final String? ipaPath;
  final int vmServicePort;
}

/// Compiles, caches, and injects `libMaclessDebugShim.dylib` into unsigned
/// Flutter iOS `--debug` bundles so Dart JIT + `flutter attach` Hot Reload work
/// on stock unmodified `iDroid` without patching `ikernel` or modifying the
/// user's Flutter project files.
final class DebugShimInjector {
  const DebugShimInjector(this._runner);

  static const int defaultVmServicePort = 8888;
  static const String dylibFileName = 'libMaclessDebugShim.dylib';
  static const String dylibInstallName = '@rpath/$dylibFileName';

  final ProcessRunner _runner;

  /// Injects `libMaclessDebugShim.dylib` into [appDir], patches its Mach-O
  /// executable with `LC_LOAD_DYLIB`, and writes a POSIX-permissioned `.ipa`
  /// to [outputIpaPath].
  Future<DebugShimResult> injectAndPackage({
    required Directory appDir,
    required String outputIpaPath,
    int vmServicePort = defaultVmServicePort,
  }) async {
    if (!appDir.existsSync()) {
      return DebugShimResult(
        ok: false,
        message: 'Built .app bundle not found at ${appDir.path}.',
      );
    }

    final dylib = await _ensureCompiledDylib(vmServicePort: vmServicePort);
    if (dylib == null) {
      return const DebugShimResult(
        ok: false,
        message:
            'Could not compile libMaclessDebugShim.dylib (need LLVM clang, '
            'ld64.lld, and xcross Darwin SDK installed).',
      );
    }

    final sep = Platform.pathSeparator;
    final frameworksDir = Directory('${appDir.path}${sep}Frameworks');
    await frameworksDir.create(recursive: true);
    final targetDylib = File('${frameworksDir.path}$sep$dylibFileName');
    await dylib.copy(targetDylib.path);

    final exeName = _readBundleExecutable(appDir) ?? 'Runner';
    final runnerFile = File('${appDir.path}$sep$exeName');
    if (!runnerFile.existsSync()) {
      return DebugShimResult(
        ok: false,
        message: 'App executable "$exeName" not found inside ${appDir.path}.',
      );
    }

    try {
      final original = await runnerFile.readAsBytes();
      final patched = MachOInjector.injectLoadDylib(original, dylibInstallName);
      await runnerFile.writeAsBytes(patched, flush: true);
    } on FormatException catch (e) {
      return DebugShimResult(
        ok: false,
        message: 'Failed to inject $dylibFileName into $exeName: ${e.message}',
      );
    }

    await IpaPackager.packageAppBundle(
      appDir: appDir,
      outputIpaPath: outputIpaPath,
      executableName: exeName,
    );

    return DebugShimResult(
      ok: true,
      ipaPath: outputIpaPath,
      vmServicePort: vmServicePort,
      message:
          'Injected $dylibFileName (JIT + Hot Reload on port $vmServicePort) -> $outputIpaPath',
    );
  }

  /// Polls `http://127.0.0.1:<port>/getVM` until the Dart VM Service inside
  /// `iDroid` responds with `200 OK` and a valid JSON-RPC VM object.
  Future<Uri?> waitForVmService({
    required int port,
    Duration timeout = const Duration(seconds: 90),
    Duration pollInterval = const Duration(milliseconds: 500),
  }) async {
    final baseUri = Uri.parse('http://127.0.0.1:$port/');
    final probeUri = Uri.parse('http://127.0.0.1:$port/getVM');
    final deadline = DateTime.now().add(timeout);

    while (DateTime.now().isBefore(deadline)) {
      final client = HttpClient()
        ..connectionTimeout = const Duration(milliseconds: 700);
      try {
        final req = await client
            .getUrl(probeUri)
            .timeout(const Duration(milliseconds: 900));
        final resp = await req.close().timeout(const Duration(milliseconds: 900));
        if (resp.statusCode == 200) {
          final body = await resp.transform(utf8.decoder).join();
          if (body.contains('"type":"VM"') || body.contains('"jsonrpc"')) {
            return baseUri;
          }
        } else {
          await resp.drain<void>();
        }
      } catch (_) {
        // Not listening yet; keep polling.
      } finally {
        client.close(force: true);
      }
      await Future<void>.delayed(pollInterval);
    }
    return null;
  }

  Future<File?> _ensureCompiledDylib({required int vmServicePort}) async {
    final iosSdk = _findInstalledIosSdk();
    final clang = await _findTool('clang', windowsFallbacks: const [
      r'C:\Program Files\LLVM\bin\clang.exe',
    ]);
    final lld = await _findTool('ld64.lld', windowsFallbacks: const [
      r'C:\Program Files\LLVM\bin\ld64.lld.exe',
    ]);
    if (iosSdk == null || clang == null || lld == null) return null;

    final sdkVersion = _extractSdkVersion(iosSdk) ?? '26.0';
    final source = shimSource(vmServicePort: vmServicePort);
    final cacheKey = _cacheKey('$iosSdk|$sdkVersion|$vmServicePort|$source');
    final cacheDir = _cacheDirectory();
    await cacheDir.create(recursive: true);

    final sep = Platform.pathSeparator;
    final cachedDylib = File('${cacheDir.path}${sep}libMaclessDebugShim-$cacheKey.dylib');
    if (cachedDylib.existsSync() && cachedDylib.lengthSync() > 4096) {
      return cachedDylib;
    }

    final tmpDir = Directory.systemTemp.createTempSync('macless_shim_');
    try {
      final srcFile = File('${tmpDir.path}${sep}MaclessDebugShim.m');
      final objFile = File('${tmpDir.path}${sep}MaclessDebugShim.o');
      final outFile = File('${tmpDir.path}$sep$dylibFileName');
      await srcFile.writeAsString(source, flush: true);

      final sysFw = '$iosSdk${sep}System${sep}Library${sep}Frameworks';
      final subFw = '$iosSdk${sep}System${sep}Library${sep}SubFrameworks';

      final compileRes = await _runner.run(clang, [
        '-target',
        'arm64-apple-ios15.0',
        '-isysroot',
        iosSdk,
        '-fobjc-arc',
        '-fPIC',
        '-O2',
        '-c',
        srcFile.path,
        '-o',
        objFile.path,
      ]);
      if (!compileRes.ok || !objFile.existsSync()) return null;

      final linkRes = await _runner.run(lld, [
        '-arch',
        'arm64',
        '-platform_version',
        'ios',
        '15.0',
        sdkVersion,
        '-syslibroot',
        iosSdk,
        '-dylib',
        '-install_name',
        dylibInstallName,
        '-F',
        sysFw,
        if (Directory(subFw).existsSync()) ...['-F', subFw],
        objFile.path,
        '-framework',
        'Foundation',
        '-lobjc',
        '-lSystem',
        '-o',
        outFile.path,
      ]);
      if (!linkRes.ok || !outFile.existsSync()) return null;

      await outFile.copy(cachedDylib.path);
      return cachedDylib;
    } finally {
      try {
        tmpDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  }

  Future<String?> _findTool(
    String name, {
    List<String> windowsFallbacks = const [],
  }) async {
    if (Platform.isWindows) {
      // Prefer stock LLVM over Swift's assertion-enabled toolchain binaries.
      for (final path in windowsFallbacks) {
        if (File(path).existsSync()) return path;
      }
    }
    return _runner.which(name);
  }

  static String? _findInstalledIosSdk() {
    final sep = Platform.pathSeparator;
    final env = Platform.environment;
    final bundleRoots = <String>[
      if (Platform.isWindows && env['APPDATA'] != null)
        '${env['APPDATA']}${sep}xcross${sep}swift-sdks${sep}xcross-darwin.artifactbundle',
      if (!Platform.isWindows && env['XDG_CONFIG_HOME'] != null)
        '${env['XDG_CONFIG_HOME']}/xcross/swift-sdks/xcross-darwin.artifactbundle',
      if (!Platform.isWindows && env['HOME'] != null)
        '${env['HOME']}/.config/xcross/swift-sdks/xcross-darwin.artifactbundle',
    ];

    for (final root in bundleRoots) {
      final sdksDir = Directory(
        '$root${sep}Developer${sep}Platforms${sep}iPhoneOS.platform${sep}Developer${sep}SDKs',
      );
      if (!sdksDir.existsSync()) continue;
      final dirs = sdksDir
          .listSync()
          .whereType<Directory>()
          .where((d) => _basename(d.path).startsWith('iPhoneOS') && _basename(d.path).endsWith('.sdk'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      final versioned = dirs.where((d) => RegExp(r'[0-9]').hasMatch(_basename(d.path)));
      if (versioned.isNotEmpty) return versioned.first.path;
      if (dirs.isNotEmpty) return dirs.first.path;
    }
    return null;
  }

  static String? _extractSdkVersion(String sdkPath) {
    final match = RegExp(r'iPhoneOS([0-9]+(?:\.[0-9]+)?)\.sdk$').firstMatch(_basename(sdkPath));
    return match?.group(1);
  }

  static Directory _cacheDirectory() {
    final sep = Platform.pathSeparator;
    final env = Platform.environment;
    if (Platform.isWindows && env['LOCALAPPDATA'] != null) {
      return Directory('${env['LOCALAPPDATA']}${sep}macless${sep}shim-cache');
    }
    final home = env['HOME'] ?? Directory.systemTemp.path;
    return Directory('$home/.cache/macless/shim-cache');
  }

  static String? _readBundleExecutable(Directory appDir) {
    final plist = File('${appDir.path}${Platform.pathSeparator}Info.plist');
    if (!plist.existsSync()) return null;
    try {
      final text = plist.readAsStringSync();
      final match = RegExp(
        r'<key>\s*CFBundleExecutable\s*</key>\s*<string>\s*([^<\s]+)\s*</string>',
      ).firstMatch(text);
      return match?.group(1);
    } catch (_) {
      return null; // Binary plist; fall back to standard Flutter 'Runner'.
    }
  }

  static String _cacheKey(String input) {
    final crc = IpaPackager.crc32(Uint8List.fromList(utf8.encode(input)));
    return crc.toRadixString(16).padLeft(8, '0');
  }

  static String _basename(String path) {
    final trimmed = path.replaceAll(RegExp(r'[\\/]+$'), '');
    final idx = trimmed.lastIndexOf(RegExp(r'[\\/]'));
    return idx >= 0 ? trimmed.substring(idx + 1) : trimmed;
  }

  /// Generates the embedded Objective-C source for `libMaclessDebugShim.dylib`.
  static String shimSource({required int vmServicePort}) => '''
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

static int macless_sysctl(int *name, u_int namelen, void *oldp, size_t *oldlenp,
                          void *newp, size_t newlen) {
  int r = sysctl(name, namelen, oldp, oldlenp, newp, newlen);
  if (r == 0 && name != NULL && namelen == 4 &&
      name[0] == CTL_KERN && name[1] == KERN_PROC && name[2] == KERN_PROC_PID &&
      oldp != NULL && oldlenp != NULL && *oldlenp >= 36) {
    uint32_t flags = 0;
    memcpy(&flags, (const uint8_t *)oldp + 32, sizeof(flags));
    flags |= 0x00000800u;
    memcpy((uint8_t *)oldp + 32, &flags, sizeof(flags));
  }
  return r;
}

static void *macless_mmap(void *addr, size_t len, int prot, int flags, int fd, off_t offset) {
  if ((flags & MAP_ANON) && (prot & PROT_EXEC)) {
    flags = (flags & ~MAP_PRIVATE) | MAP_SHARED | MAP_JIT;
  }
  return mmap(addr, len, prot, flags, fd, offset);
}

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
        if (saved != NULL) memcpy(saved, (const void *)src_page, aligned_len);
      }
      int desired_prot = ((r_info.protection & VM_PROT_READ) ? PROT_READ : 0) |
                         ((r_info.protection & VM_PROT_WRITE) ? PROT_WRITE : 0) |
                         ((r_info.protection & VM_PROT_EXECUTE) ? PROT_EXEC : 0);
      if (mmap((void *)src_page, aligned_len, PROT_READ | PROT_WRITE,
               MAP_FIXED | MAP_SHARED | MAP_ANON | MAP_JIT, -1, 0) != MAP_FAILED) {
        if (saved != NULL) memcpy((void *)src_page, saved, aligned_len);
        (void)mprotect((void *)src_page, aligned_len, desired_prot);
      }
      free(saved);
    }
  }
  return vm_remap(target_task, target_address, size, mask, flags,
                  src_task, src_address, copy,
                  cur_protection, max_protection, inheritance);
}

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
    [args addObject:@"--vm-service-port=$vmServicePort"];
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
''';
}
