import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';
import 'package:material_ui/material_ui.dart';

import 'core/frame_stats.dart';
import 'ui/speedtest/grid_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Portrait only, on every device.
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  // Android phones often start apps at 60 Hz; ask for the screen's fastest rate.
  // (iPads with ProMotion run at 120 Hz through the Info.plist setting.)
  if (Platform.isAndroid) {
    try {
      await FlutterDisplayMode.setHighRefreshRate();
    } catch (_) {}
  }
  // Room for about 15 decoded full-screen pages; pages far behind you are let go.
  PaintingBinding.instance.imageCache
    ..maximumSizeBytes = 250 << 20
    ..maximumSize = 400;
  FrameStats.instance; // start measuring from launch
  runApp(const MioApp());
}

class MioApp extends StatelessWidget {
  const MioApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Mio Manga',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.dark,
      darkTheme: ThemeData(
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFFB9A3E3), brightness: Brightness.dark),
        // Apple-style scrolling feel (bounce, flick) on every device.
        platform: TargetPlatform.iOS,
      ),
      home: const GridPage(),
    );
  }
}
