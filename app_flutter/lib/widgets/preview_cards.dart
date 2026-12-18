import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../data/animations_catalog.dart';
import '../data/text_catalog.dart';
import '../data/transitions_catalog.dart';

/// Live animated preview thumbnail for any of the 112 transitions.
class LiveTransitionCard extends StatefulWidget {
  final TransitionPreset preset;
  final bool selected;
  final VoidCallback onTap;

  const LiveTransitionCard({
    super.key,
    required this.preset,
    required this.selected,
    required this.onTap,
  });

  @override
  State<LiveTransitionCard> createState() => _LiveTransitionCardState();
}

class _LiveTransitionCardState extends State<LiveTransitionCard> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))..repeat();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final key = widget.preset.shaderKey;
    return InkWell(
      onTap: widget.onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        width: 86,
        padding: const EdgeInsets.all(5),
        decoration: BoxDecoration(
          color: const Color(0xFF1A1E2A),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: widget.selected ? const Color(0xFF00E5FF) : const Color(0x29FFFFFF),
            width: widget.selected ? 1.8 : 1,
          ),
        ),
        child: Column(
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(7),
                child: AnimatedBuilder(
                  animation: _ctrl,
                  builder: (_, __) {
                    final t = _ctrl.value;
                    final slideX = key.contains('left')
                        ? -t * 48
                        : (key.contains('right') ? t * 48 : 0.0);
                    final scale = key.contains('zoom') ? (1.0 + 0.45 * math.sin(t * math.pi)) : 1.0;
                    final angle = (key.contains('spin') || key.contains('cube')) ? t * math.pi * 0.5 : 0.0;
                    final flash = (key.contains('flash') || key.contains('light') || key.contains('glow'))
                        ? (math.sin(t * math.pi) * 0.65)
                        : 0.0;
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        Container(color: const Color(0xFF2B3554), child: const Center(child: Text('A', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.white54)))),
                        Opacity(
                          opacity: key.contains('fade') || key.contains('dissolve') ? t : 0.85,
                          child: Transform.translate(
                            offset: Offset(slideX, 0),
                            child: Transform.rotate(
                              angle: angle,
                              child: Transform.scale(
                                scale: scale,
                                child: Container(
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      colors: [
                                        const Color(0xFF00E5FF).withOpacity(0.85),
                                        const Color(0xFF7DF3FF).withOpacity(0.85),
                                      ],
                                    ),
                                  ),
                                  child: const Center(child: Text('B', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.white))),
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (flash > 0) Container(color: Colors.white.withOpacity(flash)),
                      ],
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              widget.preset.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10, color: widget.selected ? Colors.white : Colors.white70, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
  }
}

/// Live animated preview card for Clip Animations (In / Out / Combo).
class LiveClipAnimCard extends StatefulWidget {
  final ClipAnimationPreset preset;
  final bool selected;
  final VoidCallback onTap;

  const LiveClipAnimCard({
    super.key,
    required this.preset,
    required this.selected,
    required this.onTap,
  });

  @override
  State<LiveClipAnimCard> createState() => _LiveClipAnimCardState();
}

class _LiveClipAnimCardState extends State<LiveClipAnimCard> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200))..repeat();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final k = widget.preset.curveKey;
    return InkWell(
      onTap: widget.onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        width: 86,
        padding: const EdgeInsets.all(5),
        decoration: BoxDecoration(
          color: const Color(0xFF1A1E2A),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: widget.selected ? const Color(0xFF00E5FF) : const Color(0x29FFFFFF),
            width: widget.selected ? 1.8 : 1,
          ),
        ),
        child: Column(
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(7),
                child: Container(
                  color: const Color(0xFF161926),
                  child: AnimatedBuilder(
                    animation: _ctrl,
                    builder: (_, __) {
                      final t = _ctrl.value;
                      double opacity = 1.0;
                      double scale = 1.0;
                      double dx = 0.0;
                      double dy = 0.0;
                      double rot = 0.0;
                      if (k.contains('fade')) opacity = widget.preset.phase == AnimationPhase.outAnim ? (1.0 - t) : t;
                      if (k.contains('zoom') || k.contains('pop') || k.contains('bounce') || k.contains('elastic')) {
                        scale = 0.55 + 0.55 * math.sin(t * math.pi);
                      }
                      if (k.contains('left')) dx = -22 * (1.0 - t);
                      if (k.contains('right')) dx = 22 * (1.0 - t);
                      if (k.contains('up')) dy = 18 * (1.0 - t);
                      if (k.contains('down')) dy = -18 * (1.0 - t);
                      if (k.contains('spin') || k.contains('flip') || k.contains('tilt')) rot = t * math.pi * 0.4;
                      if (k.contains('shake') || k.contains('glitch') || k.contains('vibrate')) {
                        dx = math.sin(t * 24) * 4;
                      }
                      return Center(
                        child: Opacity(
                          opacity: opacity.clamp(0.1, 1.0).toDouble(),
                          child: Transform.translate(
                            offset: Offset(dx, dy),
                            child: Transform.rotate(
                              angle: rot,
                              child: Transform.scale(
                                scale: scale,
                                child: Container(
                                  width: 44,
                                  height: 30,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(5),
                                    gradient: const LinearGradient(colors: [Color(0xFF00E5FF), Color(0xFF7DF3FF)]),
                                  ),
                                  child: const Icon(Icons.person, size: 18, color: Colors.white),
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              widget.preset.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10, color: widget.selected ? Colors.white : Colors.white70, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
  }
}

/// Live animated preview card for Text Animations.
class LiveTextAnimCard extends StatefulWidget {
  final TextAnimationPreset preset;
  final bool selected;
  final VoidCallback onTap;

  const LiveTextAnimCard({
    super.key,
    required this.preset,
    required this.selected,
    required this.onTap,
  });

  @override
  State<LiveTextAnimCard> createState() => _LiveTextAnimCardState();
}

class _LiveTextAnimCardState extends State<LiveTextAnimCard> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200))..repeat();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.preset.name.toLowerCase();
    return InkWell(
      onTap: widget.onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        width: 90,
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: const Color(0xFF1A1E2A),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: widget.selected ? const Color(0xFF00E5FF) : const Color(0x29FFFFFF),
            width: widget.selected ? 1.8 : 1,
          ),
        ),
        child: Column(
          children: [
            Expanded(
              child: Container(
                width: double.infinity,
                decoration: BoxDecoration(color: const Color(0xFF161926), borderRadius: BorderRadius.circular(6)),
                child: AnimatedBuilder(
                  animation: _ctrl,
                  builder: (_, __) {
                    final t = _ctrl.value;
                    final scale = n.contains('pop') || n.contains('bounce') || n.contains('zoom')
                        ? (0.7 + 0.35 * math.sin(t * math.pi))
                        : 1.0;
                    final dy = n.contains('up') || n.contains('rise') ? (1.0 - t) * 10 : 0.0;
                    final dx = n.contains('shake') || n.contains('glitch') ? math.sin(t * 20) * 3 : 0.0;
                    final txt = n.contains('type') ? 'TEXT'.substring(0, (1 + (t * 4).floor()).clamp(1, 4).toInt()) : 'TEXT';
                    return Center(
                      child: Transform.translate(
                        offset: Offset(dx, dy),
                        child: Transform.scale(
                          scale: scale,
                          child: Text(
                            txt,
                            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13, color: Colors.white),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              widget.preset.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 10, color: Colors.white70, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
  }
}
