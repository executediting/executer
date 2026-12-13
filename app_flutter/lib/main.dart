import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'screens/projects_hub_screen.dart';
import 'services/engine_ffi.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final engine = EngineBridge();
  final docs = await getApplicationDocumentsDirectory();
  engine.init('${docs.path}/ExecutorStudioV2');
  final profile = engine.probeDevice();
  runApp(ExecutorStudioV2App(engine: engine, profile: profile));
}

class ExecutorStudioV2App extends StatelessWidget {
  final EngineBridge engine;
  final DeviceProfile profile;
  const ExecutorStudioV2App({super.key, required this.engine, required this.profile});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Executor Studio v2',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true),
      home: ProjectsHubScreen(engine: engine, profile: profile),
    );
  }
}
