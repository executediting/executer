class AudioLibraryItem {
  final String id;
  final String title;
  final String category;
  final int durationSec;
  final int bpm;
  final bool isSfx;
  final bool isCopyrightFree;

  const AudioLibraryItem({
    required this.id,
    required this.title,
    required this.category,
    required this.durationSec,
    this.bpm = 0,
    this.isSfx = false,
    this.isCopyrightFree = true,
  });
}

class AudioCatalog {
  static const List<String> musicCategories = [
    'All',
    'Vlog & Lifestyle',
    'Cinematic',
    'Podcast & Soft',
    'Lo-Fi & Chill',
    'Upbeat & Pop',
    'Motivational',
    'Ambient & Calm',
    'Corporate & Tech',
  ];

  static const List<String> sfxCategories = [
    'All',
    'Whoosh & Swoosh',
    'Impact & Boom',
    'UI & Clicks',
    'Riser & Tension',
    'Transition & Glitch',
    'Bell & Ding',
    'Pop & Bubble',
    'Nature & Ambience',
  ];

  static final List<AudioLibraryItem> music = _buildMusic();
  static final List<AudioLibraryItem> sfx = _buildSfx();

  static List<AudioLibraryItem> _buildMusic() {
    const specs = <String, List<String>>{
      'Vlog & Lifestyle': [
        'Morning Coffee', 'City Walk', 'Sunny Drive', 'Weekend Vibes', 'Golden Hour',
        'Happy Steps', 'Travel Diary', 'Breezy Street', 'Fresh Start', 'Acoustic Smile',
        'Island Hop', 'Summer Breeze', 'Bright Days',
      ],
      'Cinematic': [
        'Horizon Rise', 'Epic Dawn', 'Oceanic Score', 'Deep Suspense', 'Mountain Echo',
        'Heroic Pulse', 'Starlight Strings', 'Dark Tension', 'Silent Drama', 'Trailer Hit',
        'Emotional Piano', 'Silver Screen', 'Grand Finale',
      ],
      'Podcast & Soft': [
        'Warm Lounge', 'Gentle Keys', 'Talk Flow', 'Midnight Radio', 'Soft Guitar',
        'Calm Studio', 'Easy Dialogue', 'Velvet Pad', 'Smooth Thoughts', 'Quiet Focus',
        'Late Night Chat', 'Subtle Groove', 'Fireside',
      ],
      'Lo-Fi & Chill': [
        'Rainy Window', 'Study Beats', 'Tape Dust', 'Dreamy Rhodes', 'Lazy Sunday',
        'Neon Rain', 'Vinyl Crackle', 'Night Bus', 'Warm Cassette', 'Moonlight Tea',
        'Cloud Drift', 'Paper Plane', 'Mellow Hop',
      ],
      'Upbeat & Pop': [
        'Electric Spark', 'Dance Floor', 'Neon Pulse', 'Funky Clap', 'Future Bass',
        'Snap Beat', 'Youth Energy', 'Retro Synth', 'Groove Box', 'Club Lights',
        'Hyper Pop', 'Party Loop', 'Bounce Track',
      ],
      'Motivational': [
        'Never Quit', 'Victory Lap', 'Rise Again', 'Focus Drive', 'Champion',
        'Breakthrough', 'Peak Climb', 'Unstoppable', 'Dream Big', 'Power Up',
        'Next Level', 'Momentum', 'Finish Line',
      ],
      'Ambient & Calm': [
        'Healing Mist', 'Soft Breeze', 'Morning Dew', 'Peaceful Mind', 'Pure Air',
        'Gentle River', 'Deep Breath', 'Floating Cloud', 'Serene Sky', 'Dawn Glow',
        'Still Water', 'Horizon Pad', 'Quiet Garden',
      ],
      'Corporate & Tech': [
        'Clean Innovation', 'Startup Pitch', 'Modern Grid', 'Digital Flow', 'Smart Future',
        'Minimal Tech', 'Data Pulse', 'Glass Office', 'Product Launch', 'AI Horizon',
        'Sleek Motion', 'Blueprint', 'Keynote Bed',
      ],
    };

    final list = <AudioLibraryItem>[];
    int idx = 1;
    specs.forEach((cat, titles) {
      for (int i = 0; i < titles.length; i++) {
        list.add(AudioLibraryItem(
          id: 'mus_${idx.toString().padLeft(3, '0')}',
          title: titles[i],
          category: cat,
          durationSec: 90 + ((idx * 17) % 120),
          bpm: 78 + ((idx * 9) % 58),
          isSfx: false,
          isCopyrightFree: true,
        ));
        idx++;
      }
    });
    return list; // 104 copyright-free music tracks
  }

  static List<AudioLibraryItem> _buildSfx() {
    const specs = <String, List<String>>{
      'Whoosh & Swoosh': [
        'Fast Whoosh', 'Deep Whoosh', 'Air Swipe', 'Whip Pan SFX', 'Soft Swoosh',
        'Wind Pass', 'Blade Swoosh', 'Reverse Whoosh', 'Heavy Sweep', 'Quick Zip',
        'Stereo Flyby', 'Silk Sweep', 'Turbo Pass',
      ],
      'Impact & Boom': [
        'Cinema Boom', 'Sub Drop', 'Punch Hit', 'Metal Slam', 'Bass Thud',
        'Deep Impact', 'Trailer Slam', 'Heartbeat Thump', 'Thunder Hit', 'Door Slam',
        'Drum Stomp', 'Anvil Strike', 'Earth Shake',
      ],
      'UI & Clicks': [
        'Mouse Click', 'Keyboard Tap', 'Switch Toggle', 'Camera Shutter', 'Focus Beep',
        'Swipe Card', 'Menu Open', 'Select Blip', 'Typewriter Key', 'Notify Chime',
        'Confirm Tick', 'Cancel Buzz', 'Scroll Tick',
      ],
      'Riser & Tension': [
        'Cinema Riser', 'Synth Sweep Up', 'Shepard Rise', 'Reverse Cymbal', 'Tension Build',
        'Suck Back', 'Heartbeat Rise', 'Laser Charge', 'String Swell', 'Air Intake',
        'Noise Riser', 'Drum Roll Up', 'Drop Build',
      ],
      'Transition & Glitch': [
        'VHS Static', 'Digital Glitch', 'Tape Stop', 'Vinyl Scratch', 'Radio Tune',
        'Signal Burst', 'TV Turn Off', 'CRT Zap', 'Data Beep', 'Modem Burst',
        'Pixel Crunch', 'Stutter Cut', 'Error Chirp',
      ],
      'Bell & Ding': [
        'Service Bell', 'Soft Ding', 'Bright Chime', 'Success Bell', 'School Bell',
        'Timer Ring', 'Crystal Ting', 'Elevator Ding', 'Wind Chime', 'Boxing Bell',
        'Magic Sparkle', 'Coin Pickup', 'Idea Bulb',
      ],
      'Pop & Bubble': [
        'Bubble Pop', 'Cork Pop', 'Mouth Pop', 'Bloop Drop', 'Cartoon Boing',
        'Spring Jump', 'Rubber Pluck', 'Water Drop', 'Snap Finger', 'Clap Single',
        'Snap Crisp', 'Bouncy Blip', 'Text Pop',
      ],
      'Nature & Ambience': [
        'Light Rain', 'Forest Birds', 'Ocean Waves', 'Campfire Crackle', 'Soft Wind',
        'City Traffic', 'Cafe Murmur', 'Night Crickets', 'Thunder Distant', 'Stream Flow',
        'Leaf Rustle', 'Studio Room Tone', 'Morning Breeze',
      ],
    };

    final list = <AudioLibraryItem>[];
    int idx = 1;
    specs.forEach((cat, titles) {
      for (final title in titles) {
        list.add(AudioLibraryItem(
          id: 'sfx_${idx.toString().padLeft(3, '0')}',
          title: title,
          category: cat,
          durationSec: 1 + (idx % 5),
          isSfx: true,
          isCopyrightFree: true,
        ));
        idx++;
      }
    });
    return list; // 104 SFX items
  }
}
