import 'dart:ffi';
import 'dart:io';
import 'package:ffi/ffi.dart';

final class ExecDeviceProfileStruct extends Struct {
  @Int32()
  external int totalRamMb;
  @Int32()
  external int cpuCores;
  @Int32()
  external int isDesktop;
  @Int32()
  external int supports2k;
  @Int32()
  external int supports4k;
  @Int32()
  external int recommendedProxy;
  @Int32()
  external int recommendedFps;
  @Int32()
  external int maxDecoderPool;
}

class DeviceProfile {
  final int totalRamMb;
  final int cpuCores;
  final bool isDesktop;
  final bool supports2k;
  final bool supports4k;
  final int recommendedProxy;
  final int recommendedFps;
  final int maxDecoderPool;

  const DeviceProfile({
    required this.totalRamMb,
    required this.cpuCores,
    required this.isDesktop,
    required this.supports2k,
    required this.supports4k,
    required this.recommendedProxy,
    required this.recommendedFps,
    required this.maxDecoderPool,
  });
}

class EngineBridge {
  DynamicLibrary? _lib;

  void init(String workspaceDir) {
    try {
      if (Platform.isAndroid) {
        _lib = DynamicLibrary.open('libexecutor_engine.so');
      } else if (Platform.isWindows) {
        _lib = DynamicLibrary.open('executor_engine.dll');
      } else if (Platform.isMacOS) {
        _lib = DynamicLibrary.open('libexecutor_engine.dylib');
      }
      final initFn = _lib?.lookupFunction<Int32 Function(Pointer<Utf8>), int Function(Pointer<Utf8>)>('exec_init_engine');
      if (initFn != null) {
        final p = workspaceDir.toNativeUtf8();
        initFn(p);
        malloc.free(p);
      }
    } catch (_) {
      _lib = null; // Safe fallback when running UI preview without compiled native lib
    }
  }

  DeviceProfile probeDevice() {
    final fn = _lib?.lookupFunction<Void Function(Pointer<ExecDeviceProfileStruct>), void Function(Pointer<ExecDeviceProfileStruct>)>('exec_probe_device');
    if (fn != null) {
      final ptr = calloc<ExecDeviceProfileStruct>();
      fn(ptr);
      final res = DeviceProfile(
        totalRamMb: ptr.ref.totalRamMb,
        cpuCores: ptr.ref.cpuCores,
        isDesktop: ptr.ref.isDesktop == 1,
        supports2k: ptr.ref.supports2k == 1,
        supports4k: ptr.ref.supports4k == 1,
        recommendedProxy: ptr.ref.recommendedProxy,
        recommendedFps: ptr.ref.recommendedFps,
        maxDecoderPool: ptr.ref.maxDecoderPool,
      );
      calloc.free(ptr);
      return res;
    }
    return DeviceProfile(
      totalRamMb: 6144,
      cpuCores: Platform.numberOfProcessors,
      isDesktop: Platform.isWindows || Platform.isMacOS || Platform.isLinux,
      supports2k: Platform.isWindows || Platform.isMacOS || Platform.isLinux,
      supports4k: false,
      recommendedProxy: 0,
      recommendedFps: 30,
      maxDecoderPool: 3,
    );
  }

  void setProxyMode(int mode) {
    final fn = _lib?.lookupFunction<Void Function(Int32), void Function(int)>('exec_set_proxy_mode');
    fn?.call(mode);
  }

  void openProject(String projectId, String jsonPath) {
    final fn = _lib?.lookupFunction<Int32 Function(Pointer<Utf8>, Pointer<Utf8>), int Function(Pointer<Utf8>, Pointer<Utf8>)>('exec_open_project');
    if (fn == null) return;
    final pId = projectId.toNativeUtf8();
    final pPath = jsonPath.toNativeUtf8();
    fn(pId, pPath);
    malloc.free(pId);
    malloc.free(pPath);
  }

  void registerPlugin(String pluginType, String path) {
    final fn = _lib?.lookupFunction<
        Int32 Function(Pointer<Utf8>, Pointer<Utf8>),
        int Function(Pointer<Utf8>, Pointer<Utf8>)>('exec_register_plugin');
    if (fn == null) return;
    final type = pluginType.toNativeUtf8();
    final pluginPath = path.toNativeUtf8();
    fn(type, pluginPath);
    malloc.free(type);
    malloc.free(pluginPath);
  }
}

typedef DeviceProfileSnap = DeviceProfile;

class EngineFfi {
  EngineFfi._();

  static final EngineFfi instance = EngineFfi._();
  final EngineBridge _bridge = EngineBridge();

  void init(String workspaceDir) => _bridge.init(workspaceDir);

  DeviceProfileSnap probeDevice() => _bridge.probeDevice();

  void openProject(String projectId, String jsonPath) =>
      _bridge.openProject(projectId, jsonPath);

  void registerPlugin(String pluginType, String path) =>
      _bridge.registerPlugin(pluginType, path);
}
