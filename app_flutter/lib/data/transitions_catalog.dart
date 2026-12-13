class TransitionPreset {
  final String id;
  final String name;
  final String category;
  final String shaderKey;
  final double defaultDuration;

  const TransitionPreset({
    required this.id,
    required this.name,
    required this.category,
    required this.shaderKey,
    this.defaultDuration = 0.5,
  });
}

class TransitionsCatalog {
  static const List<String> categories = [
    'All',
    'Basic',
    'Camera',
    'Light & Glow',
    'Glitch',
    'Geometric',
    'Zoom & Spin',
    'Split & Wipe',
    'Blur & Motion',
  ];

  static final List<TransitionPreset> all = _build();

  static List<TransitionPreset> _build() {
    const specs = <String, List<String>>{
      'Basic': [
        'Cross Dissolve', 'Dip to Black', 'Dip to White', 'Smooth Fade', 'Additive Dissolve',
        'Film Dissolve', 'Non-Additive Mix', 'Soft Cut', 'Luma Fade', 'Warm Fade',
        'Cool Fade', 'Vignette Fade', 'Flash Cut', 'Shutter Fade',
      ],
      'Camera': [
        'Whip Pan Left', 'Whip Pan Right', 'Whip Pan Up', 'Whip Pan Down', 'Handheld Shake',
        'Crash Zoom', 'Dolly In', 'Dolly Out', 'Rack Focus', 'Camera Snap',
        'Tilt Shift', 'Swish Pan', 'Quick Jolt', 'Lens Bump',
      ],
      'Light & Glow': [
        'Light Leak Warm', 'Light Leak Cyan', 'Flare Burn', 'Prism Glow', 'Optical Flash',
        'Strobe Pulse', 'Sunbeam Sweep', 'Neon Bloom', 'Dreamy Haze', 'Bokeh Dissolve',
        'Overexpose Flash', 'Starburst Wipe', 'Aurora Glow', 'Golden Burn',
      ],
      'Glitch': [
        'RGB Split', 'Digital Tear', 'VHS Tracking', 'Scanline Glitch', 'Pixelate Smash',
        'Data Moshing', 'Chromatic Jitter', 'Static Burst', 'Cyber Flicker', 'Signal Drop',
        'Block Corrupt', 'CRT Power Off', 'CRT Power On', 'Glitch Slice',
      ],
      'Geometric': [
        'Circle Iris In', 'Circle Iris Out', 'Diamond Reveal', 'Star Wipe', 'Heart Wipe',
        'Hexagon Grid', 'Mosaic Flip', 'Cube Rotate Left', 'Cube Rotate Right', 'Page Curl',
        'Origami Fold', 'Kaleidoscope', 'Triangle Split', 'Checkerboard',
      ],
      'Zoom & Spin': [
        'Zoom In', 'Zoom Out', 'Zoom Blur', 'Hyper Zoom', 'Spin Clockwise',
        'Spin Counter', 'Vortex Twist', 'Swirl Mix', 'Barrel Roll', 'Tunnel Warp',
        'Pinch Zoom', 'Fisheye Pop', 'Spiral Out', 'Whip Spin',
      ],
      'Split & Wipe': [
        'Split Left', 'Split Right', 'Split Vertical', 'Split Horizontal', 'Barn Doors Open',
        'Barn Doors Close', 'Diagonal Wipe', 'Venetian Blinds', 'Clock Wipe', 'Radial Sweep',
        'Slide Left', 'Slide Right', 'Slide Up', 'Slide Down',
      ],
      'Blur & Motion': [
        'Gaussian Cross', 'Directional Blur H', 'Directional Blur V', 'Radial Blur', 'Spin Blur',
        'Ghost Trail', 'Echo Fade', 'Smear Left', 'Smear Right', 'Water Ripple',
        'Dream Wave', 'Heat Haze', 'Soft Focus', 'Velocity Morph',
      ],
    };

    final list = <TransitionPreset>[];
    int idx = 1;
    specs.forEach((cat, names) {
      for (final name in names) {
        final slug = name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_');
        list.add(TransitionPreset(
          id: 'tr_${idx.toString().padLeft(3, '0')}',
          name: name,
          category: cat,
          shaderKey: slug,
        ));
        idx++;
      }
    });
    return list; // 112 transitions
  }
}
