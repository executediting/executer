enum AnimationPhase { inAnim, outAnim, combo }

class ClipAnimationPreset {
  final String id;
  final String name;
  final AnimationPhase phase;
  final String category;
  final String curveKey;
  final double defaultDuration;

  const ClipAnimationPreset({
    required this.id,
    required this.name,
    required this.phase,
    required this.category,
    required this.curveKey,
    this.defaultDuration = 0.5,
  });
}

class AnimationsCatalog {
  static const List<String> categories = [
    'All',
    'Fade & Pop',
    'Zoom & Scale',
    'Slide & Whip',
    'Rotate & Flip',
    'Bounce & Elastic',
    'Shake & Glitch',
  ];

  static final List<ClipAnimationPreset> all = _build();

  static List<ClipAnimationPreset> _build() {
    const inNames = <String, List<String>>{
      'Fade & Pop': ['Fade In', 'Soft Appear', 'Pop In', 'Mini Zoom Fade', 'Flash In', 'Glow Appear'],
      'Zoom & Scale': ['Zoom In', 'Zoom Out Drop', 'Snap Scale', 'Unfold V', 'Unfold H', 'Crystal Zoom'],
      'Slide & Whip': ['Slide Left', 'Slide Right', 'Slide Up', 'Slide Down', 'Whip In Left', 'Whip In Right'],
      'Rotate & Flip': ['Spin In CW', 'Spin In CCW', 'Flip X', 'Flip Y', 'Pendulum In', 'Tilt Drop'],
      'Bounce & Elastic': ['Bounce Up', 'Bounce Down', 'Elastic Pop', 'Rubber Scale', 'Spring Left', 'Spring Right'],
      'Shake & Glitch': ['Glitch In', 'Jitter Appear', 'RGB Snap', 'Vibrate In', 'Flicker On', 'Shockwave'],
    };

    const outNames = <String, List<String>>{
      'Fade & Pop': ['Fade Out', 'Soft Vanish', 'Pop Out', 'Dim Out', 'Flash Out', 'Glow Fade'],
      'Zoom & Scale': ['Zoom Out', 'Shrink Away', 'Collapse V', 'Collapse H', 'Warp Away', 'Pinch Out'],
      'Slide & Whip': ['Slide Out Left', 'Slide Out Right', 'Slide Out Up', 'Slide Out Down', 'Whip Out Left', 'Whip Out Right'],
      'Rotate & Flip': ['Spin Out CW', 'Spin Out CCW', 'Flip Out X', 'Flip Out Y', 'Swing Away', 'Tumble Out'],
      'Bounce & Elastic': ['Bounce Out', 'Drop Out', 'Elastic Shrink', 'Snap Away', 'Rebound Left', 'Rebound Right'],
      'Shake & Glitch': ['Glitch Out', 'Static Off', 'CRT Shutdown', 'Signal Lost', 'Flicker Off', 'Pixel Scatter'],
    };

    const comboNames = <String, List<String>>{
      'Fade & Pop': ['Pulse Pop', 'Beat Breathe', 'Flash Combo', 'Zoom & Fade', 'Double Pop', 'Spotlight'],
      'Zoom & Scale': ['Zoom1', 'Zoom2', 'Stretch Bounce', 'Pendulum Zoom', 'Distort In-Out', 'Hyper Scale'],
      'Slide & Whip': ['Slide & Bounce', 'Train Left', 'Train Right', 'Elevator Up', 'Pan & Tilt', 'Cross Glide'],
      'Rotate & Flip': ['Spin & Zoom', '3D Flip Loop', 'Wobble Spin', 'Card Flip', 'Tilt Sway', 'Gyro Twist'],
      'Bounce & Elastic': ['Bouncy Ball', 'Jelly Wobble', 'Spring Loop', 'Yo-Yo Pop', 'Boing Wave', 'Trampoline'],
      'Shake & Glitch': ['Bass Shake', 'Handheld Float', 'RGB Pulse', 'Earthquake', 'Strobe Glitch', 'Heartbeat'],
    };

    final list = <ClipAnimationPreset>[];
    int idx = 1;
    void addGroup(AnimationPhase phase, Map<String, List<String>> map) {
      map.forEach((cat, names) {
        for (final name in names) {
          list.add(ClipAnimationPreset(
            id: 'anim_${idx.toString().padLeft(3, '0')}',
            name: name,
            phase: phase,
            category: cat,
            curveKey: name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_'),
          ));
          idx++;
        }
      });
    }

    addGroup(AnimationPhase.inAnim, inNames);
    addGroup(AnimationPhase.outAnim, outNames);
    addGroup(AnimationPhase.combo, comboNames);
    return list; // 108 clip animations
  }
}
