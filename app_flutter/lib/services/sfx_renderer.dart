import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../models/project_model.dart';

class SfxRenderer {
  WebViewController? _controller;
  final Completer<void> _ready = Completer<void>();
  final Map<String, _PendingRender> _pending = {};

  void attach(WebViewController controller) {
    _controller = controller;
    if (!_ready.isCompleted) _ready.complete();
  }

  void handleMessage(String message) {
    try {
      final data = jsonDecode(message) as Map<String, dynamic>;
      final id = data['id'] as String?;
      if (id == null) return;
      final pending = _pending[id];
      if (pending == null) return;
      final error = data['error'] as String?;
      if (error != null) {
        pending.completer.completeError(StateError(error));
        _pending.remove(id);
        return;
      }
      final index = (data['index'] as num).toInt();
      final total = (data['total'] as num).toInt();
      final chunk = data['data'] as String;
      if (index < 0 || total < 1 || index >= total) {
        throw const FormatException('Invalid WebAudio result chunk.');
      }
      pending.chunks[index] = chunk;
      if (pending.chunks.length == total) {
        try {
          pending.completer.complete(base64Decode(
            List.generate(total, (i) => pending.chunks[i]!).join(),
          ));
          _pending.remove(id);
        } on FormatException catch (error) {
          pending.completer.completeError(error);
          _pending.remove(id);
        }
      }
    } on FormatException catch (error) {
      debugPrint('Unable to decode generated SFX result: $error');
    } on TypeError catch (error) {
      debugPrint('Generated SFX result has an invalid shape: $error');
    }
  }

  Future<String?> render(TimelineClip clip) async {
    final cacheDirectory = await getTemporaryDirectory();
    final signature = _signature(clip);
    final id = _safeName(clip.id);
    final tag = _safeName(clip.sfxQuery.toLowerCase());
    final cachedFile = File('${cacheDirectory.path}/sfx_${id}_${tag}_$signature.wav');
    if (await cachedFile.exists() && await cachedFile.length() > 44) {
      return cachedFile.path;
    }

    final existing = await _findFallback(clip, cacheDirectory);
    if (clip.sfxJsCode.trim().isEmpty) return existing;
    if (!Platform.isAndroid) {
      debugPrint('WebAudio SFX rendering is unavailable on this platform.');
      return existing;
    }

    final requestId = '${DateTime.now().microsecondsSinceEpoch}_${_pending.length}';
    final pending = _PendingRender();
    _pending[requestId] = pending;
    final renderResult = pending.completer.future.timeout(const Duration(seconds: 45));
    try {
      await _ready.future.timeout(const Duration(seconds: 10));
      final controller = _controller;
      if (controller == null) {
        throw StateError('The hidden SFX WebView did not initialize.');
      }
      await controller.loadHtmlString(_renderDocument(
        requestId,
        clip.sfxJsCode,
        (clip.end - clip.start).clamp(0.05, 30.0).toDouble(),
        clip.paramsValues,
      ));
      final bytes = await renderResult;
      if (bytes.length <= 44) throw StateError('Generated SFX WAV contains no audio samples.');
      await cachedFile.writeAsBytes(bytes, flush: true);
      return cachedFile.path;
    } catch (error) {
      debugPrint('Generated SFX render failed for ${clip.id}: $error');
      return existing;
    } finally {
      _pending.remove(requestId);
    }
  }

  String _renderDocument(
    String requestId,
    String source,
    double duration,
    Map<String, dynamic> params,
  ) {
    final safeSource = jsonEncode(source);
    final safeParams = jsonEncode(params);
    return '''
<!doctype html><html><body><script>
const requestId=${jsonEncode(requestId)};
const source=$safeSource;
const params=$safeParams;
function send(value){SfxResult.postMessage(JSON.stringify(value));}
function encodeWav(buffer){
  const channels=buffer.numberOfChannels, frames=buffer.length, dataBytes=frames*channels*2;
  const bytes=new ArrayBuffer(44+dataBytes), view=new DataView(bytes);
  const text=(offset,value)=>{for(let i=0;i<value.length;i++)view.setUint8(offset+i,value.charCodeAt(i));};
  text(0,'RIFF');view.setUint32(4,36+dataBytes,true);text(8,'WAVE');text(12,'fmt ');
  view.setUint32(16,16,true);view.setUint16(20,1,true);view.setUint16(22,channels,true);
  view.setUint32(24,buffer.sampleRate,true);view.setUint32(28,buffer.sampleRate*channels*2,true);
  view.setUint16(32,channels*2,true);view.setUint16(34,16,true);text(36,'data');
  view.setUint32(40,dataBytes,true);
  const planes=Array.from({length:channels},(_,channel)=>buffer.getChannelData(channel));
  let offset=44;
  for(let frame=0;frame<frames;frame++)for(let channel=0;channel<channels;channel++){
    const sample=Math.max(-1,Math.min(1,planes[channel][frame]));
    view.setInt16(offset,sample<0?sample*32768:sample*32767,true);offset+=2;
  }
  return new Uint8Array(bytes);
}
function base64Chunks(bytes){
  const binary=[];for(let i=0;i<bytes.length;i+=8192){
    binary.push(String.fromCharCode(...bytes.subarray(i,Math.min(i+8192,bytes.length))));
  }
  const encoded=btoa(binary.join('')),size=48000,total=Math.ceil(encoded.length/size);
  for(let index=0;index<total;index++)send({id:requestId,index,total,data:encoded.slice(index*size,(index+1)*size)});
}
(async()=>{
  try{
    if(!window.OfflineAudioContext)throw new Error('OfflineAudioContext is unsupported.');
    const renderContext=new OfflineAudioContext(2,Math.ceil(${duration}*44100),44100);
    const context=renderContext,audioContext=renderContext;
    const run=new Function('context','audioContext','offlineContext','params',
      'return (async()=>{'+source+'})()');
    await run(context,audioContext,renderContext,params);
    const audio=await renderContext.startRendering();
    base64Chunks(encodeWav(audio));
  }catch(error){send({id:requestId,error:String(error)});}
})();
</script></body></html>
''';
  }

  Future<String?> _findFallback(TimelineClip clip, Directory directory) async {
    final uri = clip.mediaUri;
    if (uri.isNotEmpty && !uri.startsWith('ai://') && !uri.startsWith('library://')) {
      if (uri.startsWith('content://')) return uri;
      if (await File(uri).exists()) return uri;
    }
    final query = clip.sfxQuery.trim().toLowerCase();
    if (query.isEmpty || !await directory.exists()) return null;
    final terms = query.split(RegExp(r'[^a-z0-9]+')).where((e) => e.length > 2).toList();
    if (terms.isEmpty) return null;
    final candidates = await directory
        .list(followLinks: false)
        .where((entity) => entity is File && entity.path.toLowerCase().endsWith('.wav'))
        .cast<File>()
        .toList();
    for (final file in candidates) {
      final filename = file.uri.pathSegments.last.toLowerCase();
      if (terms.any(filename.contains)) return file.path;
    }
    return null;
  }

  static String _signature(TimelineClip clip) {
    final encoded = jsonEncode({
      'code': clip.sfxJsCode,
      'params': _sortValue(clip.paramsValues),
      'duration': (clip.end - clip.start).clamp(0.05, 30.0).toDouble(),
    });
    var hash = 0x811c9dc5;
    for (final unit in encoded.codeUnits) {
      hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  static Object? _sortValue(Object? value) {
    if (value is Map) {
      final entries = value.entries.toList()
        ..sort((left, right) => left.key.toString().compareTo(right.key.toString()));
      return {
        for (final entry in entries) entry.key.toString(): _sortValue(entry.value),
      };
    }
    if (value is List) return value.map(_sortValue).toList();
    return value;
  }

  static String _safeName(String value) =>
      value.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
}

class _PendingRender {
  final Completer<List<int>> completer = Completer<List<int>>();
  final Map<int, String> chunks = {};
}

class SfxRenderHost extends StatefulWidget {
  final SfxRenderer renderer;

  const SfxRenderHost({super.key, required this.renderer});

  @override
  State<SfxRenderHost> createState() => _SfxRenderHostState();
}

class _SfxRenderHostState extends State<SfxRenderHost> {
  late final WebViewController _controller;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController();
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    try {
      await _controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      await _controller.setBackgroundColor(Colors.transparent);
      await _controller.addJavaScriptChannel(
        'SfxResult',
        onMessageReceived: (message) => widget.renderer.handleMessage(message.message),
      );
      await _controller.loadHtmlString('<!doctype html><html><body></body></html>');
      widget.renderer.attach(_controller);
    } catch (error) {
      debugPrint('Unable to initialize WebAudio SFX renderer: $error');
    }
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: Opacity(
          opacity: 0,
          child: SizedBox(
            width: 1,
            height: 1,
            child: WebViewWidget(controller: _controller),
          ),
        ),
      );
}
