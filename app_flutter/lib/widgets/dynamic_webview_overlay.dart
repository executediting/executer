import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

class OverlayTransformDelta {
  final double dx;
  final double dy;
  final double scale;
  final double rotation;

  const OverlayTransformDelta({
    required this.dx,
    required this.dy,
    required this.scale,
    required this.rotation,
  });
}

class DynamicWebViewOverlay extends StatefulWidget {
  final String htmlCode;
  final double time;
  final Map<String, dynamic> params;
  final bool selected;
  final ValueChanged<OverlayTransformDelta>? onTransform;

  const DynamicWebViewOverlay({
    super.key,
    required this.htmlCode,
    required this.time,
    required this.params,
    this.selected = false,
    this.onTransform,
  });

  @override
  State<DynamicWebViewOverlay> createState() => _DynamicWebViewOverlayState();
}

class _DynamicWebViewOverlayState extends State<DynamicWebViewOverlay> {
  late final WebViewController _controller;
  bool _pageReady = false;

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
        'DynamicOverlay',
        onMessageReceived: _handleGesture,
      );
      await _controller.setNavigationDelegate(
        NavigationDelegate(
          onPageFinished: (_) {
            _pageReady = true;
            unawaited(_syncTimelineState());
          },
        ),
      );
      if (mounted) await _loadHtml();
    } catch (error) {
      debugPrint('Unable to initialize dynamic HTML preview: $error');
    }
  }

  @override
  void didUpdateWidget(covariant DynamicWebViewOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.htmlCode != widget.htmlCode) {
      unawaited(_loadHtml());
    } else if (_pageReady) {
      unawaited(_syncTimelineState());
    }
  }

  Future<void> _loadHtml() async {
    _pageReady = false;
    try {
      await _controller.loadHtmlString(_wrapHtml(widget.htmlCode));
    } catch (error) {
      debugPrint('Unable to load dynamic HTML preview: $error');
    }
  }

  String _wrapHtml(String source) {
    final bootstrap = '''
<style>
html,body{margin:0;width:100%;height:100%;overflow:hidden;background:transparent!important}
*,*::before,*::after{box-sizing:border-box}
</style>
<script>
(() => {
  const originalSeek = window.seekTo;
  const originalUpdate = window.updateParams;
  window.seekTo = (seconds) => {
    window.__timelineTime = Number(seconds) || 0;
    if (typeof originalSeek === 'function') originalSeek(window.__timelineTime);
    document.dispatchEvent(new CustomEvent('timeline:seek', {detail: window.__timelineTime}));
  };
  window.updateParams = (params) => {
    window.__timelineParams = params || {};
    if (typeof originalUpdate === 'function') originalUpdate(window.__timelineParams);
    document.dispatchEvent(new CustomEvent('timeline:params', {detail: window.__timelineParams}));
  };
  window.setOverlaySelected = (selected) => { window.__overlaySelected = !!selected; };
  let points = new Map(), gesture = null;
  const distance = (a,b) => Math.hypot(a.x-b.x,a.y-b.y);
  const angle = (a,b) => Math.atan2(b.y-a.y,b.x-a.x);
  document.addEventListener('pointerdown', e => {
    if (!window.__overlaySelected || e.pointerType === 'mouse') return;
    points.set(e.pointerId, {x:e.clientX,y:e.clientY});
    if (points.size === 1) {
      gesture = {x:e.clientX,y:e.clientY,centerX:e.clientX,centerY:e.clientY,scale:1,rotation:0};
    } else if (points.size === 2) {
      const pair = Array.from(points.values());
      gesture = {x:0,y:0,centerX:(pair[0].x+pair[1].x)/2,centerY:(pair[0].y+pair[1].y)/2,
        scale:Math.max(distance(pair[0],pair[1]),1),rotation:angle(pair[0],pair[1])};
    }
  }, {passive:true});
  document.addEventListener('pointermove', e => {
    if (!gesture || !points.has(e.pointerId)) return;
    points.set(e.pointerId, {x:e.clientX,y:e.clientY});
    let dx,dy,scale=1,rotation=0;
    if (points.size > 1) {
      const pair = Array.from(points.values());
      const cx=(pair[0].x+pair[1].x)/2, cy=(pair[0].y+pair[1].y)/2;
      dx=(cx-gesture.centerX)/Math.max(innerWidth,1);
      dy=(cy-gesture.centerY)/Math.max(innerHeight,1);
      scale=Math.max(distance(pair[0],pair[1]),1)/gesture.scale;
      rotation=angle(pair[0],pair[1])-gesture.rotation;
      gesture.centerX=cx; gesture.centerY=cy;
      gesture.scale=Math.max(distance(pair[0],pair[1]),1);
      gesture.rotation=angle(pair[0],pair[1]);
    } else {
      const point=points.values().next().value;
      dx=(point.x-gesture.x)/Math.max(innerWidth,1);
      dy=(point.y-gesture.y)/Math.max(innerHeight,1);
      gesture.x=point.x; gesture.y=point.y;
    }
    if (window.DynamicOverlay) DynamicOverlay.postMessage(JSON.stringify({dx,dy,scale,rotation}));
  }, {passive:true});
  const finish = e => { points.delete(e.pointerId); if (points.size === 0) gesture=null; };
  document.addEventListener('pointerup',finish,{passive:true});
  document.addEventListener('pointercancel',finish,{passive:true});
})();
</script>
''';
    final lower = source.toLowerCase();
    final closingBody = lower.lastIndexOf('</body>');
    if (closingBody >= 0) {
      return '${source.substring(0, closingBody)}$bootstrap${source.substring(closingBody)}';
    }
    if (lower.contains('<html')) {
      final closingHtml = lower.lastIndexOf('</html>');
      final insertion = closingHtml >= 0 ? closingHtml : source.length;
      return '${source.substring(0, insertion)}$bootstrap${source.substring(insertion)}';
    }
    return '<!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no"></head><body>$source$bootstrap</body></html>';
  }

  Future<void> _syncTimelineState() async {
    if (!_pageReady) return;
    final params = jsonEncode(widget.params);
    try {
      await _controller.runJavaScript(
        'window.setOverlaySelected(${widget.selected});'
        'if(window.seekTo)window.seekTo(${widget.time});'
        'if(window.updateParams)window.updateParams($params);',
      );
    } catch (error) {
      debugPrint('Unable to update dynamic HTML preview state: $error');
    }
  }

  void _handleGesture(JavaScriptMessage message) {
    final callback = widget.onTransform;
    if (callback == null) return;
    try {
      final data = jsonDecode(message.message) as Map<String, dynamic>;
      callback(OverlayTransformDelta(
        dx: (data['dx'] as num).toDouble(),
        dy: (data['dy'] as num).toDouble(),
        scale: (data['scale'] as num).toDouble(),
        rotation: (data['rotation'] as num).toDouble(),
      ));
    } on FormatException catch (error) {
      debugPrint('Ignoring malformed dynamic overlay gesture: $error');
    } on TypeError catch (error) {
      debugPrint('Ignoring invalid dynamic overlay gesture: $error');
    }
  }

  @override
  Widget build(BuildContext context) => WebViewWidget(controller: _controller);
}
