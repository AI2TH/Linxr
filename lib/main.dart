import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'l10n/app_strings.dart';
import 'screens/terminal_screen.dart';
import 'screens/containers_screen.dart';
import 'screens/marketplace_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/files_screen.dart';
import 'screens/desktop_screen.dart';
import 'services/desktop_service.dart';
import 'services/vm_platform.dart';
import 'theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  FlutterError.onError = (FlutterErrorDetails details) {
    FlutterError.presentError(details);
    debugPrint('Linxr Startup FlutterError: ${details.exceptionAsString()}');
  };

  ErrorWidget.builder = (FlutterErrorDetails details) {
    return Scaffold(
      backgroundColor: const Color(0xFF1E1E1E),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, color: Colors.amber, size: 48),
                const SizedBox(height: 16),
                const Text(
                  'Linxr Encountered an Issue',
                  style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Text(
                  details.exceptionAsString(),
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                  textAlign: TextAlign.center,
                  maxLines: 6,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  };

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => VmState()),
        ChangeNotifierProvider(create: (_) => LocaleController()),
      ],
      child: const AlpineApp(),
    ),
  );
}

class AlpineApp extends StatelessWidget {
  const AlpineApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Linxr',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.dark(
          primary: AppColors.primary,
          secondary: AppColors.secondary,
          surface: AppColors.surface,
        ),
        scaffoldBackgroundColor: AppColors.background,
        appBarTheme: const AppBarTheme(
          backgroundColor: AppColors.background,
          foregroundColor: Colors.white,
          elevation: 0,
        ),
        navigationBarTheme: NavigationBarThemeData(
          backgroundColor: AppColors.navRail,
          indicatorColor: AppColors.primary.withOpacity(0.2),
          labelTextStyle: WidgetStateProperty.all(
            const TextStyle(color: Colors.white70, fontSize: 11),
          ),
          iconTheme: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return const IconThemeData(color: AppColors.primary);
            }
            return IconThemeData(color: Colors.white.withOpacity(0.4));
          }),
        ),
        useMaterial3: true,
      ),
      home: const MainScreen(),
    );
  }
}

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  int _selectedIndex = 0;
  final Set<int> _loadedIndices = {0};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        context.read<VmState>().refreshStatus();
      }
    });
  }

  Widget _buildScreen(int index) {
    if (!_loadedIndices.contains(index)) {
      return const SizedBox.shrink();
    }
    switch (index) {
      case 0:
        return const _HomeScreen();
      case 1:
        return const TerminalScreen();
      case 2:
        return const ContainersScreen();
      case 3:
        return const MarketplaceScreen();
      case 4:
        return const FilesScreen();
      case 5:
        return const SettingsScreen();
      default:
        return const SizedBox.shrink();
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return Scaffold(
      body: IndexedStack(
        index: _selectedIndex,
        children: List.generate(6, (i) => _buildScreen(i)),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _selectedIndex,
        onDestinationSelected: (i) {
          setState(() {
            _loadedIndices.add(i);
            _selectedIndex = i;
          });
        },
        destinations: [
          NavigationDestination(icon: const Icon(Icons.home), label: s.navHome),
          NavigationDestination(icon: const Icon(Icons.terminal), label: s.navTerminal),
          NavigationDestination(icon: const Icon(Icons.widgets), label: s.navContainers),
          NavigationDestination(icon: const Icon(Icons.storefront), label: s.navMarketplace),
          NavigationDestination(icon: const Icon(Icons.folder_open), label: s.navFiles),
          NavigationDestination(icon: const Icon(Icons.settings), label: s.navSettings),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Home screen
// ---------------------------------------------------------------------------

class _HomeScreen extends StatelessWidget {
  const _HomeScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Linxr'),
        centerTitle: false,
        actions: [
          IconButton(
            icon: const Icon(Icons.desktop_windows_outlined),
            tooltip: context.l10n.virtualDesktop,
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const DesktopScreen()),
              );
            },
          ),
        ],
      ),
      body: const SingleChildScrollView(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _StatusCard(),
              SizedBox(height: 16),
              _SshInfoCard(),
              SizedBox(height: 16),
              _VirtualDesktopCard(),
              SizedBox(height: 16),
              _ControlButton(),
              SizedBox(height: 16),
              _SystemLogConsole(),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard();

  @override
  Widget build(BuildContext context) {
    final vm = context.watch<VmState>();
    final s = context.l10n;

    final (label, color, icon) = switch (vm.status) {
      'running'  => (s.statusRunning, AppColors.secondary, Icons.check_circle),
      'booting'  => (s.statusBooting, AppColors.warning, Icons.hourglass_top),
      'starting' => (s.statusStarting, AppColors.warning, Icons.hourglass_top),
      'error'    => (s.statusError, AppColors.danger, Icons.error),
      _          => (s.statusStopped, Colors.white38, Icons.stop_circle_outlined),
    };

    return Card(
      color: AppColors.surface,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Row(
          children: [
            Icon(icon, color: color, size: 36),
            const SizedBox(width: 16),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(s.alpineVm,
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(color: Colors.white)),
                const SizedBox(height: 4),
                Text(label,
                    style: TextStyle(color: color, fontWeight: FontWeight.bold)),
                if (vm.errorMessage != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(vm.errorMessage!,
                        style: const TextStyle(
                            color: AppColors.danger, fontSize: 12)),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SshInfoCard extends StatelessWidget {
  const _SshInfoCard();

  @override
  Widget build(BuildContext context) {
    final isRunning = context.watch<VmState>().isRunning;
    final s = context.l10n;

    return Card(
      color: AppColors.surface,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.terminal, color: AppColors.primary, size: 20),
                const SizedBox(width: 8),
                Text(s.shellAccess,
                    style: Theme.of(context)
                        .textTheme
                        .titleSmall
                        ?.copyWith(color: Colors.white)),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              s.shellAccessDesc,
              style: const TextStyle(color: Colors.white54, fontSize: 13),
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.black38,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                'ssh root@localhost -p 2222  # password: Settings > SSH access',
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 12,
                  color: isRunning ? AppColors.secondary : Colors.white38,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VirtualDesktopCard extends StatelessWidget {
  const _VirtualDesktopCard();

  @override
  Widget build(BuildContext context) {
    final vm = context.watch<VmState>();
    final s = context.l10n;
    final isVmRunning = vm.isRunning;
    final isDesktopRunning = vm.isDesktopRunning;
    final status = vm.desktopStatus;
    final res = status['resolution'] ?? '1280x720';

    if (!isVmRunning) {
      return Card(
        color: AppColors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              const Icon(Icons.desktop_windows_outlined, color: Colors.white38, size: 28),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.virtualDesktop,
                      style: const TextStyle(color: Colors.white70, fontSize: 14, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      s.startVmForGui,
                      style: TextStyle(color: Colors.white.withOpacity(0.4), fontSize: 12),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Card(
      color: AppColors.surface,
      elevation: 2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: isDesktopRunning ? AppColors.secondary.withOpacity(0.5) : Colors.white10,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.desktop_windows,
                  color: isDesktopRunning ? AppColors.secondary : AppColors.primary,
                  size: 26,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            s.virtualDesktop,
                            style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: isDesktopRunning
                                  ? AppColors.secondary.withOpacity(0.2)
                                  : Colors.white10,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              isDesktopRunning ? s.runningBadge : s.stoppedBadge,
                              style: TextStyle(
                                color: isDesktopRunning ? AppColors.secondary : Colors.white54,
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        isDesktopRunning
                            ? 'Active: $res · http://localhost:6080'
                            : 'Run full desktop apps (Terminal, Files, Editor)',
                        style: TextStyle(color: Colors.white.withOpacity(0.6), fontSize: 12),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.settings_outlined, size: 20, color: Colors.white70),
                  tooltip: 'Desktop Settings',
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const DesktopScreen()),
                    );
                  },
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (isDesktopRunning) ...[
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      icon: const Icon(Icons.touch_app, size: 18),
                      label: Text(s.launch, style: const TextStyle(fontWeight: FontWeight.bold)),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      onPressed: () async {
                        await vm.refreshDesktopStatus(force: true);
                        if (!context.mounted) return;
                        if (!vm.isDesktopRunning) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Virtual Desktop is not running. Tap Manage to start or inspect logs.')),
                          );
                          return;
                        }
                        final port = (vm.desktopStatus['web_port'] as num?)?.toInt() ?? DesktopService.defaultWebPort;
                        await DesktopService.launchDesktopInApp(port: port, context: context);
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.tune, size: 16),
                    label: Text(s.manage),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white70,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      side: BorderSide(color: Colors.white.withOpacity(0.2)),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const DesktopScreen()),
                      );
                    },
                  ),
                ],
              ),
            ] else ...[
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      icon: Icon(
                        status['installed'] == true ? Icons.play_arrow_rounded : Icons.download_rounded,
                        size: 20,
                      ),
                      label: Text(
                        vm.isDesktopLoading
                            ? s.startingDesktop
                            : (status['installed'] == true ? s.startDesktop : s.installDesktop),
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary.withOpacity(0.9),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      onPressed: vm.isDesktopLoading
                          ? null
                          : () async {
                              if (status['installed'] != true) {
                                Navigator.of(context).push(
                                  MaterialPageRoute(builder: (_) => const DesktopScreen()),
                                );
                                return;
                              }
                              void showFailure(String reason) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(s.failedStartDesktop(reason)),
                                    backgroundColor: AppColors.danger,
                                    duration: const Duration(seconds: 8),
                                    action: SnackBarAction(
                                      label: s.details,
                                      textColor: Colors.white,
                                      onPressed: () => Navigator.of(context).push(
                                        MaterialPageRoute(builder: (_) => const DesktopScreen()),
                                      ),
                                    ),
                                  ),
                                );
                              }
                              try {
                                // Start with the settings of the last session
                                // (resolution and Openbox/XFCE), not the defaults.
                                await vm.startDesktop(
                                  resolution: status['resolution']?.toString() ?? '1280x720',
                                  wm: status['wm']?.toString() ?? 'openbox',
                                );
                                await vm.refreshDesktopStatus(force: true);
                                if (context.mounted && !vm.isDesktopRunning) {
                                  final err = vm.desktopStatus['error']?.toString() ?? '';
                                  showFailure(err.isNotEmpty ? err : 'Unknown error');
                                }
                              } on PlatformException catch (e) {
                                if (context.mounted) showFailure(e.message ?? e.code);
                              } catch (e) {
                                if (context.mounted) showFailure('$e');
                              }
                            },
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.tune, size: 16),
                    label: Text(s.configure),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white70,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      side: BorderSide(color: Colors.white.withOpacity(0.2)),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const DesktopScreen()),
                      );
                    },
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ControlButton extends StatelessWidget {
  const _ControlButton();

  @override
  Widget build(BuildContext context) {
    final vm = context.watch<VmState>();
    final s = context.l10n;

    if (vm.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (vm.isBooting) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Center(child: CircularProgressIndicator()),
          const SizedBox(height: 10),
          Text(
            s.bootingSshHint,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white38, fontSize: 12),
          ),
        ],
      );
    }

    if (vm.isRunning) {
      return FilledButton.icon(
        onPressed: () => vm.stopVm(),
        icon: const Icon(Icons.stop),
        label: Text(s.stopVm),
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.danger,
          padding: const EdgeInsets.symmetric(vertical: 14),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FilledButton.icon(
          onPressed: () => vm.startVm(),
          icon: const Icon(Icons.play_arrow),
          label: Text(s.startVm),
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.primary,
            padding: const EdgeInsets.symmetric(vertical: 14),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          s.bootReadyHint,
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.white38, fontSize: 12),
        ),
      ],
    );
  }
}

class _SystemLogConsole extends StatefulWidget {
  const _SystemLogConsole();

  @override
  State<_SystemLogConsole> createState() => _SystemLogConsoleState();
}

class _SystemLogConsoleState extends State<_SystemLogConsole> {
  bool _isExpanded = false;
  List<String> _logs = [];
  Timer? _timer;
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _fetchLogs();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _fetchLogs());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _fetchLogs() async {
    final newLogs = await VmPlatform.getVmLogs();
    if (mounted && newLogs.length != _logs.length) {
      setState(() {
        _logs = newLogs;
      });
      if (_scrollController.hasClients && _isExpanded) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final vm = context.watch<VmState>();
    final s = context.l10n;
    final isBooting = vm.isBooting;

    // Auto-expand logs while booting
    final showLogs = _isExpanded || isBooting;

    return Card(
      color: AppColors.surface,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () {
              setState(() {
                _isExpanded = !_isExpanded;
              });
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  const Icon(Icons.bug_report_outlined, color: Colors.white70, size: 18),
                  const SizedBox(width: 8),
                  Text(
                    '${s.systemVmLogs} (${_logs.length})',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.copy, size: 16, color: Colors.white54),
                    tooltip: s.copyLogs,
                    onPressed: _logs.isEmpty
                        ? null
                        : () {
                            Clipboard.setData(ClipboardData(text: _logs.join('\n')));
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(s.logsCopied),
                                duration: const Duration(seconds: 2),
                              ),
                            );
                          },
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline, size: 16, color: Colors.white54),
                    tooltip: s.clearLogs,
                    onPressed: _logs.isEmpty
                        ? null
                        : () async {
                            await VmPlatform.clearVmLogs();
                            setState(() {
                              _logs.clear();
                            });
                          },
                  ),
                  Icon(
                    showLogs ? Icons.expand_less : Icons.expand_more,
                    color: Colors.white54,
                  ),
                ],
              ),
            ),
          ),
          if (showLogs)
            Container(
              height: 180,
              decoration: const BoxDecoration(
                color: Colors.black45,
                border: Border(top: BorderSide(color: Colors.white10)),
              ),
              child: _logs.isEmpty
                  ? const Center(
                      child: Text(
                        'No logs recorded yet.',
                        style: TextStyle(color: Colors.white38, fontSize: 12),
                      ),
                    )
                  : ListView.builder(
                      controller: _scrollController,
                      padding: const EdgeInsets.all(10),
                      itemCount: _logs.length,
                      itemBuilder: (context, index) {
                        return SelectableText(
                          _logs[index],
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 11,
                            color: Colors.white70,
                            height: 1.3,
                          ),
                        );
                      },
                    ),
            ),
        ],
      ),
    );
  }
}
