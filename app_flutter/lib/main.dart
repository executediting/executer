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
    return MaterialApp(
      title: 'Executer Pro',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true),
      home: const ProjectsHubScreen(),
    );
  }
}
