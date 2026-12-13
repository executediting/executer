import 'package:flutter/material.dart';

class FontPreset {
  final String id;
  final String name;
  final String category;
  final String fontFamily;
  final FontWeight weight;
  final bool isItalic;

  const FontPreset({
    required this.id,
    required this.name,
    required this.category,
    required this.fontFamily,
    this.weight = FontWeight.w600,
    this.isItalic = false,
  });
}

class TextStylePreset {
  final String id;
  final String name;
  final String category;
  final Color textColor;
  final Color? strokeColor;
  final Color? backgroundColor;
  final Color? glowColor;
  final double letterSpacing;
  final bool uppercase;

  const TextStylePreset({
    required this.id,
    required this.name,
    required this.category,
    required this.textColor,
    this.strokeColor,
    this.backgroundColor,
    this.glowColor,
    this.letterSpacing = 0.0,
    this.uppercase = false,
  });
}

class TextAnimationPreset {
  final String id;
  final String name;
  final String phase; // 'In', 'Out', 'Loop'
  final String category;

  const TextAnimationPreset({
    required this.id,
    required this.name,
    required this.phase,
    required this.category,
  });
}

class TextCatalog {
  static const List<String> fontCategories = [
    'All',
    'Modern Sans',
    'Bold Display',
    'Serif & Editorial',
    'Hindi / Multilingual',
    'Handwriting & Script',
    'Mono & Tech',
  ];

  static const List<String> styleCategories = [
    'All',
    'YouTube & Reels',
    'Neon & Glow',
    'Subtitle & Caption',
    'Minimal & Clean',
    'Badge & Boxed',
  ];

  static final List<FontPreset> fonts = _buildFonts();
  static final List<TextStylePreset> styles = _buildStyles();
  static final List<TextAnimationPreset> animations = _buildTextAnimations();

  static List<FontPreset> _buildFonts() {
    const specs = <String, List<String>>{
      'Modern Sans': [
        'Inter', 'Poppins', 'Montserrat', 'DM Sans', 'Plus Jakarta Sans', 'Outfit',
        'Manrope', 'Urbanist', 'Rubik', 'Work Sans', 'Nunito', 'Quicksand',
        'Lato', 'Open Sans', 'Roboto', 'Figtree', 'Sora', 'Lexend',
      ],
      'Bold Display': [
        'Bebas Neue', 'Anton', 'Oswald', 'Impact', 'Syne', 'Archivo Black',
        'Bangers', 'Righteous', 'Titan One', 'Alfa Slab One', 'Barlow Condensed',
        'Teko', 'Russo One', 'Staatliches', 'Black Ops One', 'Bungee', 'Luckiest Guy',
      ],
      'Serif & Editorial': [
        'Playfair Display', 'Merriweather', 'Lora', 'Cinzel', 'Cormorant Garamond',
        'Libre Baskerville', 'DM Serif Display', 'Fraunces', 'Bodoni Moda', 'Prata',
        'PT Serif', 'EB Garamond', 'Spectral', 'Crimson Pro', 'Newsreader', 'Yeseva One',
      ],
      'Hindi / Multilingual': [
        'Noto Sans Devanagari', 'Poppins Devanagari', 'Hind', 'Kalam', 'Teko Devanagari',
        'Mukta', 'Martel', 'Rozha One', 'Tiro Devanagari Hindi', 'Baloo 2',
        'Gotu', 'Yatra One', 'Rajdhani', 'Karma', 'Arya', 'Eczar',
      ],
      'Handwriting & Script': [
        'Pacifico', 'Dancing Script', 'Caveat', 'Satisfy', 'Great Vibes', 'Lobster',
        'Sacramento', 'Shadows Into Light', 'Indie Flower', 'Permanent Marker',
        'Amatic SC', 'Kaushan Script', 'Yellowtail', 'Courgette', 'Cookie', 'Patrick Hand',
      ],
      'Mono & Tech': [
        'JetBrains Mono', 'Fira Code', 'Space Mono', 'IBM Plex Mono', 'Roboto Mono',
        'Source Code Pro', 'Inconsolata', 'Share Tech Mono', 'Orbitron', 'Chakra Petch',
        'Audiowide', 'Oxanium', 'Michroma', 'Press Start 2P', 'VT323', 'Silkscreen',
        'Syne Mono', 'Space Grotesk', 'Exo 2', 'Rajdhani Tech',
      ],
    };

    final list = <FontPreset>[];
    int idx = 1;
    specs.forEach((cat, names) {
      for (final name in names) {
        final fam = cat == 'Serif & Editorial'
            ? 'serif'
            : (cat == 'Mono & Tech' ? 'monospace' : 'sans-serif');
        list.add(FontPreset(
          id: 'font_${idx.toString().padLeft(3, '0')}',
          name: name,
          category: cat,
          fontFamily: fam,
          weight: cat == 'Bold Display' ? FontWeight.w900 : FontWeight.w600,
        ));
        idx++;
      }
    });
    return list; // 103 fonts
  }

  static List<TextStylePreset> _buildStyles() {
    const colors = <Color>[
      Color(0xFFFFFFFF), Color(0xFFFFD54F), Color(0xFF00E5FF), Color(0xFFFF4081),
      Color(0xFF69F0AE), Color(0xFFFF6E40), Color(0xFFB388FF), Color(0xFFFF5252),
      Color(0xFF40C4FF), Color(0xFFEEFF41),
    ];
    const cats = ['YouTube & Reels', 'Neon & Glow', 'Subtitle & Caption', 'Minimal & Clean', 'Badge & Boxed'];
    const prefixes = [
      'Viral Hook', 'Creator Bold', 'Podcast Clean', 'Reel Pop', 'Vlog Header',
      'Cyber Neon', 'Studio Glow', 'Mint Spark', 'Sunset Fire', 'Ice Laser',
      'Netflix Sub', 'Docu Crisp', 'Hormozi Highlight', 'Hinglish Caption', 'Cinema Sub',
      'Pure White', 'Soft Slate', 'Editorial Serif', 'Warm Cream', 'Glass Air',
      'Amber Pill', 'Violet Tag', 'Crimson Alert', 'Teal Lower3rd', 'Dark Slate Box',
    ];
    final list = <TextStylePreset>[];
    int idx = 1;
    for (int round = 0; round < 5; round++) {
      for (int i = 0; i < prefixes.length; i++) {
        if (list.length >= 105) break;
        final cat = cats[i ~/ 5];
        final col = colors[(i + round) % colors.length];
        list.add(TextStylePreset(
          id: 'tstyle_${idx.toString().padLeft(3, '0')}',
          name: round == 0 ? prefixes[i] : '${prefixes[i]} ${round + 1}',
          category: cat,
          textColor: cat == 'Badge & Boxed' ? Colors.white : col,
          strokeColor: cat == 'YouTube & Reels' || cat == 'Subtitle & Caption' ? Colors.black : null,
          backgroundColor: cat == 'Badge & Boxed' ? col.withOpacity(0.85) : (cat == 'Subtitle & Caption' ? Colors.black54 : null),
          glowColor: cat == 'Neon & Glow' ? col : null,
          letterSpacing: cat == 'Minimal & Clean' ? 1.5 : 0.4,
          uppercase: cat == 'YouTube & Reels' || cat == 'Badge & Boxed',
        ));
        idx++;
      }
    }
    return list; // 105 text styles
  }

  static List<TextAnimationPreset> _buildTextAnimations() {
    const namesByPhase = <String, List<String>>{
      'In': [
        'Typewriter', 'Pop Up', 'Fade Word', 'Slide Up', 'Slide Left', 'Slide Right',
        'Bounce In', 'Zoom Reveal', 'Glitch Reveal', 'Blur Focus', 'Stamp Drop',
        'Wipe Left', 'Wipe Right', 'Expand Letter', 'Flip Up', 'Rotate In',
        'Spring Pop', 'Ink Spread', 'Mask Reveal', 'Rise Soft', 'Snap In',
        'Neon Flicker On', 'Wave In', 'Flash Appear', 'Shutter In', 'Drop Bounce',
        'Stretch In', 'Float Up', 'Roll In', 'Sparkle In', 'Zoom Out In',
        'Tilt In', 'Split Reveal', 'Kinetic Slide', 'Karaoke Fill',
      ],
      'Out': [
        'Fade Out', 'Backspace', 'Slide Down', 'Slide Out Left', 'Slide Out Right',
        'Shrink Out', 'Blur Away', 'Glitch Vanish', 'Drop Out', 'Wipe Away',
        'Collapse', 'Flip Out', 'Rotate Out', 'Smoke Fade', 'Flash Out',
        'Neon Off', 'Scatter Out', 'Zip Out', 'Pop Away', 'Zoom Away',
        'Float Away', 'Roll Out', 'Split Exit', 'Curtain Close', 'Dim Out',
        'Snap Out', 'Wave Out', 'Fold Out', 'Shrink Letter', 'Shatter Fade',
        'Sweep Out', 'Elastic Exit', 'Twist Out', 'Flicker Off', 'Evaporate',
      ],
      'Loop': [
        'Wave Bounce', 'Neon Pulse', 'Float Hover', 'Heartbeat', 'Shake Bass',
        'Glitch Loop', 'Color Cycle', 'Breath Scale', 'Type Cursor', 'Swing Pendulum',
        'Tilt Rock', 'Jitter Subtle', 'Bounce Word', 'Flash Beat', 'Shimmer',
        'Slide Marquee', 'Vibrate', 'Wobble', 'Spin Slow', 'Glow Wave',
        'Zoom Pulse', 'Pop Rhythm', 'Drift Left', 'Drift Right', 'Flicker',
        'Echo Trail', 'Elastic Pulse', 'Highlight Sweep', 'Jump Text', 'Roll Loop',
        'Sparkle Loop', 'Sway', 'Beat Sync', 'Cinema Drift', 'Subtitle Bounce',
      ],
    };

    final list = <TextAnimationPreset>[];
    int idx = 1;
    namesByPhase.forEach((phase, names) {
      for (final name in names) {
        list.add(TextAnimationPreset(
          id: 'tanim_${idx.toString().padLeft(3, '0')}',
          name: name,
          phase: phase,
          category: phase,
        ));
        idx++;
      }
    });
    return list; // 105 text animations
  }
}
