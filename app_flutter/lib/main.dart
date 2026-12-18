import 'package:flutter/material.dart';
import 'screens/projects_hub_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ExecutorStudioV2App());
}

class ExecutorStudioV2App extends StatelessWidget {
  const ExecutorStudioV2App({super.key});

  @override
  Widget build(BuildContext context) {
    const accent = Color(0xFF00E5FF);
    const background = Color(0xFF04050A);
    final baseTheme = ThemeData.dark(useMaterial3: true);
    return MaterialApp(
      title: 'Executer Pro',
      debugShowCheckedModeBanner: false,
      theme: baseTheme.copyWith(
        colorScheme: ColorScheme.fromSeed(
          seedColor: accent,
          brightness: Brightness.dark,
        ).copyWith(
          primary: accent,
          secondary: const Color(0xFF7DF3FF),
          surface: const Color(0xFF090B12),
          error: const Color(0xFFFF4D6D),
        ),
        scaffoldBackgroundColor: background,
        canvasColor: background,
        cardColor: const Color(0xFF161926),
        dividerColor: Colors.white.withValues(alpha: 0.09),
        textTheme: baseTheme.textTheme.apply(fontFamily: 'Roboto'),
      ),
      home: const ProjectsHubScreen(),
    );
  }
}
