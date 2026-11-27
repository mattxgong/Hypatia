import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'config/theme.dart';
import 'providers/class_provider.dart';
import 'providers/theme_provider.dart';
import 'screens/class_settings_screen.dart';
import 'screens/home_screen.dart';
import 'widgets/backend_gate.dart';
import 'widgets/common/hypatia_about_button.dart';
import 'widgets/common/provider_setup_prompt.dart';
import 'widgets/sidebar/class_dropdown.dart' show showCreateClassDialog;

/// The router's navigator, for dialogs opened from outside the widget tree
/// (the system tray menu).
final rootNavigatorKey = GlobalKey<NavigatorState>();

final routerProvider = Provider<GoRouter>((ref) {
  return GoRouter(
    navigatorKey: rootNavigatorKey,
    initialLocation: '/',
    routes: [
      GoRoute(
        path: '/',
        builder: (context, state) =>
            const ProviderSetupPrompt(child: _ClassRedirectScreen()),
      ),
      GoRoute(
        path: '/class/:classId',
        builder: (context, state) {
          final classId = state.pathParameters['classId']!;
          return _ClassRouteSync(
            classId: classId,
            child: const ProviderSetupPrompt(child: HomeScreen()),
          );
        },
      ),
      GoRoute(
        path: '/class/:classId/settings',
        builder: (context, state) {
          final classId = state.pathParameters['classId']!;
          return _ClassRouteSync(
            classId: classId,
            child: const ClassSettingsScreen(),
          );
        },
      ),
    ],
  );
});

class _ClassRedirectScreen extends ConsumerWidget {
  const _ClassRedirectScreen();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final classesAsync = ref.watch(classListProvider);

    // While the list is being refetched (e.g. right after a delete) `when`
    // still hands us the previous value. Redirecting on that would send us
    // straight back to a class that no longer exists, so wait it out.
    if (classesAsync.isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    return classesAsync.when(
      loading: () =>
          const Scaffold(body: Center(child: CircularProgressIndicator())),
      error: (e, _) =>
          Scaffold(body: Center(child: Text('Error loading classes: $e'))),
      data: (classes) {
        if (classes.isNotEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted) context.go('/class/${classes.first.id}');
          });
          return const Scaffold(body: SizedBox.shrink());
        }
        return const _NoClassesScreen();
      },
    );
  }
}

class _ClassRouteSync extends ConsumerStatefulWidget {
  const _ClassRouteSync({required this.classId, required this.child});

  final String classId;
  final Widget child;

  @override
  ConsumerState<_ClassRouteSync> createState() => _ClassRouteSyncState();
}

class _ClassRouteSyncState extends ConsumerState<_ClassRouteSync> {
  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (mounted) {
        ref.read(currentClassIdProvider.notifier).state = widget.classId;
      }
    });
  }

  @override
  void didUpdateWidget(covariant _ClassRouteSync oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.classId != widget.classId) {
      Future.microtask(() {
        if (mounted) {
          ref.read(currentClassIdProvider.notifier).state = widget.classId;
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    // If the class this route points at is gone (deleted from the settings
    // screen, or from another window), bounce back to '/' instead of rendering
    // a screen bound to a dead id.
    final classesAsync = ref.watch(classListProvider);
    final classes = classesAsync.valueOrNull;
    if (!classesAsync.isLoading &&
        classes != null &&
        !classes.any((c) => c.id == widget.classId)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) context.go('/');
      });
      return const Scaffold(body: SizedBox.shrink());
    }

    return widget.child;
  }
}

class _NoClassesScreen extends ConsumerWidget {
  const _NoClassesScreen();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      appBar: AppBar(actions: const [HypatiaAboutButton()]),
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.school_outlined,
              size: 64,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(height: 16),
            Text(
              'Welcome to Hypatia',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 8),
            const Text('Create a class to get started.'),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: () => showCreateClassDialog(context, ref),
              icon: const Icon(Icons.add),
              label: const Text('Create Class'),
            ),
          ],
        ),
      ),
    );
  }
}

class HypatiaApp extends ConsumerWidget {
  const HypatiaApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(themeModeProvider);
    final router = ref.watch(routerProvider);

    return MaterialApp.router(
      title: 'Hypatia',
      debugShowCheckedModeBanner: false,
      theme: HypatiaTheme.lightTheme,
      darkTheme: HypatiaTheme.darkTheme,
      themeMode: themeMode,
      routerConfig: router,
      // The bridge gives packages still on the old package:flutter/material.dart
      // (math, video controls, PDF viewer, QR scanner) this app's colours and
      // text styles; they'd fall back to the default theme otherwise. Remove it
      // once they move to material_ui.
      builder: (context, child) =>
          // ignore: deprecated_member_use
          MaterialUiCompatibilityBridge(child: BackendGate(child: child!)),
    );
  }
}
