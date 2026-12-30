import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:package_info_plus/package_info_plus.dart';
import '../constants.dart';
import '../l10n/app_strings.dart';
import '../services/marketplace_service.dart';
import '../services/vm_platform.dart';
import '../theme.dart';
import '../widgets/ssh_access_card.dart';
import '../widgets/vm_release_card.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  // shared_preferences v2+ automatically prepends "flutter." to every key,
  // so use bare key names here — they are stored as "flutter.vcpu_count" etc.,
  // which is what VmManager.kt reads from FlutterSharedPreferences.
  static const _kVcpu      = 'vcpu_count';
  static const _kRam       = 'ram_mb';
  static const _kDisk      = 'disk_gb';
  static const _kSdcardPath = 'sdcard_path';
  static const _kApkMirror  = 'apk_mirror';
  static const _kVmBackend  = 'vm_backend';

  // Default shared folder when the user has never picked one.
  // Matches the value VmManager.kt falls back to when no pref is set.
  static const _defaultSdcardPath = '/storage/emulated/0/LinxrShare';

  DeviceInfo? _device;
  VmBackendStatus? _backendStatus;
  String _vmBackend = 'auto';
  int? _vcpu;   // null = auto
  int? _ramMb;  // null = auto
  int? _diskGb; // null = auto
  String _sdcardPath = _defaultSdcardPath;
  final TextEditingController _customPathController = TextEditingController();
  bool _loaded = false;
  bool _resetting = false;
  bool _restarting = false;
  String? _loadError;
  String _version = '';
  bool _requireSignedCatalog = false;
  String _apkMirror = ApkMirrors.defaultUrl;

  // ── Derived ranges from device info ────────────────────────────────────────

  int get _maxVcpu => _device?.cores ?? 4;

  // Total RAM rounded down to nearest 512 MB step, min 512
  int get _maxRamMb {
    final total = _device?.totalRamMb ?? 4096;
    return max(512, (total ~/ 512) * 512);
  }

  // Free storage minus 2 GB headroom, min 8
  int get _maxDiskGb {
    final free = _device?.freeStorageGb ?? 32;
    return max(8, free - 2);
  }

  // Auto defaults — mirrors VmManager.kt logic
  int get _autoVcpu => _device?.autoVcpu ?? max(1, (_device?.cores ?? 4) ~/ 2);
  int get _autoRamMb {
    final total = _device?.totalRamMb ?? 4096;
    return max(512, total ~/ 4);
  }
  // "Auto" creates the disk at the base image size (VmManager.kt
  // VM_DISK_SIZE_GB), not at the free storage size shown before.
  int get _autoDiskGb => _device?.autoDiskGb ?? DeviceInfo.defaultAutoDiskGb;

  // A set size is capped to free storage minus 2 GB, and never below the
  // base image size (VmManager.availableOverlaySizeGb).
  int _createdDiskGb(int pref) =>
      max(_autoDiskGb, min(pref, (_device?.freeStorageGb ?? 32) - 2));

  // Effective displayed values (user setting or auto default)
  int get _effectiveVcpu   => _vcpu   ?? _autoVcpu;
  int get _effectiveRamMb  => _ramMb  ?? _autoRamMb;
  int get _effectiveDiskGb => _diskGb ?? _autoDiskGb;

  // ── Lifecycle ───────────────────────────────────────────────────────────────

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _customPathController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final results = await Future.wait([
        VmPlatform.getDeviceInfo(),
        VmPlatform.getBackendStatus(),
        SharedPreferences.getInstance(),
        PackageInfo.fromPlatform(),
      ]);
      if (!mounted) return;
      final device  = results[0] as DeviceInfo;
      final backend = results[1] as VmBackendStatus;
      final prefs   = results[2] as SharedPreferences;
      final pkg     = results[3] as PackageInfo;
      setState(() {
        _device = device;
        _backendStatus = backend;
        _vmBackend = prefs.getString(_kVmBackend) ?? 'auto';
        _version = pkg.version;
        int? getIntSafe(String key) {
          final val = prefs.get(key);
          if (val is int) return val;
          if (val is String) return int.tryParse(val);
          if (val is double) return val.toInt();
          return null;
        }
        final v = getIntSafe(_kVcpu);
        final r = getIntSafe(_kRam);
        final d = getIntSafe(_kDisk);
        _vcpu   = (v != null && v > 0) ? v : null;
        _ramMb  = (r != null && r > 0) ? r : null;
        _diskGb = (d != null && d > 0) ? d : null;
        _sdcardPath = prefs.getString(_kSdcardPath) ?? _defaultSdcardPath;
        _requireSignedCatalog =
            prefs.getBool(MarketplaceService.requireSignedPrefKey) ?? false;
        _apkMirror = prefs.getString(_kApkMirror) ?? ApkMirrors.defaultUrl;
        // Seed the custom-path field only when the current path doesn't match
        // one of the quick options, so the field starts empty for quick picks.
        if (!_isQuickPath(_sdcardPath)) {
          _customPathController.text = _sdcardPath;
        }
        _loaded = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = e.toString();
        _loaded = true;
      });
    }
  }

  // ── Persist ─────────────────────────────────────────────────────────────────

  Future<void> _saveVcpu(int? value) async {
    final prefs = await SharedPreferences.getInstance();
    setState(() => _vcpu = value);
    if (value == null) await prefs.remove(_kVcpu);
    else await prefs.setInt(_kVcpu, value);
  }

  Future<void> _saveRam(int? value) async {
    final prefs = await SharedPreferences.getInstance();
    setState(() => _ramMb = value);
    if (value == null) await prefs.remove(_kRam);
    else await prefs.setInt(_kRam, value);
  }

  Future<void> _saveDisk(int? value, BuildContext context) async {
    final oldValue = _diskGb;
    final prefs = await SharedPreferences.getInstance();
    setState(() => _diskGb = value);
    if (value == null) await prefs.remove(_kDisk);
    else await prefs.setInt(_kDisk, value);

    // If the disk size actually changed, remind the user to reset storage.
    if (oldValue != value && mounted) {
      final vm = context.read<VmState>();
      final messenger = ScaffoldMessenger.of(context);
      messenger.clearSnackBars();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Disk size changed to ${value != null ? _createdDiskGb(value) : _autoDiskGb} GB. '
            'Reset VM Storage to apply.',
          ),
          duration: const Duration(seconds: 6),
          action: SnackBarAction(
            label: 'Reset',
            textColor: AppColors.danger,
            onPressed: () => _resetStorage(vm),
          ),
        ),
      );
    }
  }

  Future<void> _saveRequireSigned(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    setState(() => _requireSignedCatalog = value);
    await prefs.setBool(MarketplaceService.requireSignedPrefKey, value);
  }

  Future<void> _saveApkMirror(String url) async {
    if (url == _apkMirror) return;
    final prefs = await SharedPreferences.getInstance();
    setState(() => _apkMirror = url);
    await prefs.setString(_kApkMirror, url);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Package mirror will apply on next VM start'),
          duration: Duration(seconds: 4),
        ),
      );
    }
  }

  Future<void> _saveVmBackend(String mode) async {
    if (mode == _vmBackend) return;
    final prefs = await SharedPreferences.getInstance();
    if (mode == 'auto') {
      await prefs.remove(_kVmBackend);
    } else {
      await prefs.setString(_kVmBackend, mode);
    }
    final updated = await VmPlatform.getBackendStatus();
    if (!mounted) return;
    setState(() {
      _vmBackend = mode;
      _backendStatus = updated;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('VM engine set to $mode (effective: ${updated.effectiveTitle}) on next VM start'),
        duration: const Duration(seconds: 4),
      ),
    );
  }

  // ── Shared folder persistence ──────────────────────────────────────────────

  /// Quick-pick locations offered to the user. Paths are absolute and rooted at
  /// `/storage/emulated/0/` (the app's external-storage view under
  /// MANAGE_EXTERNAL_STORAGE). `LinxrShare` is the default created by the app.
  static const _quickSdcardOptions = <(String, String)>[
    ('Downloads',  '/storage/emulated/0/Download'),
    ('Documents',  '/storage/emulated/0/Documents'),
    ('DCIM',       '/storage/emulated/0/DCIM'),
    ('LinxrShare', '/storage/emulated/0/LinxrShare'),
  ];

  static bool _isQuickPath(String path) {
    for (final (_, p) in _quickSdcardOptions) {
      if (path == p) return true;
    }
    return false;
  }

  /// Returns true when [path] matches one of the quick options or the default.
  /// Used to decide which chip is highlighted as currently selected.
  bool _isPathSelected(String path) => _sdcardPath == path;

  Future<void> _saveSdcardPath(String value, {bool showSnack = true}) async {
    final trimmed = value.trim();
    if (trimmed.isEmpty || trimmed == _sdcardPath) return;

    final prefs = await SharedPreferences.getInstance();
    setState(() => _sdcardPath = trimmed);
    await prefs.setString(_kSdcardPath, trimmed);

    if (showSnack && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Shared folder will apply on next VM start'),
          duration: Duration(seconds: 4),
        ),
      );
    }
  }

  Future<void> _pickFolder() async {
    try {
      final channel = MethodChannel('com.ai2th.linxr/vm');
      final String? path = await channel.invokeMethod<String>('pickFolder');
      if (path != null && path.isNotEmpty) {
        _customPathController.text = path;
        await _saveSdcardPath(path);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not open system file manager: $e')),
        );
      }
    }
  }

  // ── Actions ─────────────────────────────────────────────────────────────────

  Future<void> _restartVm(VmState vm) async {
    setState(() => _restarting = true);
    try {
      await vm.stopVm();
      await Future.delayed(const Duration(seconds: 1));
      await vm.startVm();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not restart VM: $e'), backgroundColor: AppColors.danger),
        );
      }
    } finally {
      if (mounted) setState(() => _restarting = false);
    }
  }

  void _showLanguagePicker(BuildContext context, LocaleController localeCtrl) {
    final s = localeCtrl.s;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: Text(s.chooseLanguage, style: const TextStyle(color: Colors.white)),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: kSupportedLanguages.map((opt) {
                final selected = localeCtrl.selectedCode == opt.code;
                final title = opt.code == 'system'
                    ? s.languageSystemDefault
                    : opt.nativeName;
                final subtitle = opt.code == 'system' ? null : opt.englishName;
                return ListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: Icon(
                    selected ? Icons.radio_button_checked : Icons.radio_button_off,
                    color: selected ? AppColors.primary : Colors.white54,
                    size: 20,
                  ),
                  title: Text(
                    title,
                    style: TextStyle(
                      color: selected ? Colors.white : Colors.white70,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                    ),
                  ),
                  subtitle: subtitle != null
                      ? Text(subtitle,
                          style: const TextStyle(color: Colors.white38, fontSize: 11))
                      : null,
                  onTap: () {
                    localeCtrl.setLanguage(opt.code);
                    Navigator.pop(ctx);
                  },
                );
              }).toList(),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(s.close),
          ),
        ],
      ),
    );
  }

  Future<void> _resetStorage(VmState vm) async {
    final s = context.read<LocaleController>().s;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: Text(s.resetStorageTitle,
            style: const TextStyle(color: Colors.white)),
        content: Text(
          s.resetStorageBody,
          style: const TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            child: Text(s.reset),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _resetting = true);
    try {
      await VmPlatform.resetStorage();
      // resetStorage stops the VM on the native side; update state
      await vm.refreshStatus();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(s.storageResetDone),
            backgroundColor: AppColors.secondary,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Reset failed: $e'),
              backgroundColor: AppColors.danger),
        );
      }
    } finally {
      if (mounted) setState(() => _resetting = false);
    }
  }

  // ── Build ────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final vm = context.watch<VmState>();
    final localeCtrl = context.watch<LocaleController>();
    final s = localeCtrl.s;
    final vmRunning = vm.isRunning || vm.isBooting;

    return Scaffold(
      appBar: AppBar(title: Text(s.navSettings), centerTitle: false),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                // ── App Logo & Info Header ───────────────────────────────────
                const SizedBox(height: 8),
                Center(
                  child: Image.asset(
                    'assets/ai2th_logo.png',
                    width: 220,
                    filterQuality: FilterQuality.high,
                  ),
                ),
                const SizedBox(height: 8),
                Center(
                  child: Text(
                    'Linxr VM Manager ${_version.isNotEmpty ? "v$_version" : ""}',
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                const Center(
                  child: Text(
                    'root@localhost:2222  ·  password under SSH access',
                    style: TextStyle(
                      color: Colors.white38,
                      fontSize: 11,
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
                const SizedBox(height: 24),

                // ── Load error banner ────────────────────────────────────────
                if (_loadError != null) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.danger.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppColors.danger.withOpacity(0.4)),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.error_outline, color: AppColors.danger, size: 18),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Failed to load settings: $_loadError',
                            style: const TextStyle(color: AppColors.danger, fontSize: 13),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                ],

                // ── VM running banner ─────────────────────────────────────────
                if (vmRunning) ...[
                  _RestartBanner(
                    restarting: _restarting,
                    onRestart: () => _restartVm(vm),
                  ),
                  const SizedBox(height: 16),
                ],

                _SectionHeader(s.language),
                const SizedBox(height: 8),
                Card(
                  color: AppColors.surface,
                  child: ListTile(
                    leading: const Icon(Icons.translate, color: AppColors.primary),
                    title: Text(s.language,
                        style: const TextStyle(color: Colors.white, fontSize: 14)),
                    subtitle: Text(
                      '${s.languageDesc} (${localeCtrl.displayNameFor(localeCtrl.selectedCode)})',
                      style: const TextStyle(color: Colors.white54, fontSize: 12),
                    ),
                    trailing: const Icon(Icons.chevron_right, color: Colors.white54),
                    onTap: () => _showLanguagePicker(context, localeCtrl),
                  ),
                ),
                const SizedBox(height: 24),
                const _SectionHeader('Virtualization Engine'),
                const SizedBox(height: 8),
                Card(
                  color: AppColors.surface,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.speed, color: AppColors.primary, size: 18),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Effective: ${_backendStatus?.effectiveTitle ?? 'QEMU TCG (Universal)'}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final (id, label) in const [
                              ('auto', 'Auto'),
                              ('qemu', 'QEMU TCG'),
                              ('avf', 'AVF / pKVM'),
                              ('uml', 'ARM64 UML (Exp)'),
                            ])
                              ChoiceChip(
                                label: Text(label),
                                selected: _vmBackend == id,
                                onSelected: (_) => _saveVmBackend(id),
                              ),
                          ],
                        ),
                        if ((_backendStatus?.backends ?? const []).isNotEmpty) ...[
                          const SizedBox(height: 12),
                          for (final cap in _backendStatus!.backends)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(
                                    cap.ready
                                        ? Icons.check_circle
                                        : (cap.supported ? Icons.info_outline : Icons.block),
                                    size: 14,
                                    color: cap.ready
                                        ? AppColors.secondary
                                        : (cap.supported ? AppColors.warning : Colors.white38),
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      '${cap.title}: ${cap.summary}',
                                      style: const TextStyle(color: Colors.white54, fontSize: 11),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 24),
                _SectionHeader(s.vmResources),
                const SizedBox(height: 8),

                // ── vCPU ──────────────────────────────────────────────────────
                _SettingCard(
                  icon: Icons.developer_board,
                  iconColor: AppColors.primary,
                  title: 'vCPU Cores',
                  isAuto: _vcpu == null,
                  valueLabel: _vcpu == null
                      ? 'Auto — $_autoVcpu vCPUs (device has $_maxVcpu cores)'
                      : '$_effectiveVcpu vCPUs assigned (device has $_maxVcpu cores)',
                  onClearAuto: () => _saveVcpu(null),
                  child: _IntSlider(
                    value: _effectiveVcpu.clamp(1, _maxVcpu),
                    min: 1,
                    max: _maxVcpu,
                    onChanged: (v) => _saveVcpu(v),
                    labelSuffix: 'core',
                    labelSuffixPlural: 'cores',
                  ),
                ),
                const SizedBox(height: 12),

                // ── RAM ───────────────────────────────────────────────────────
                _SettingCard(
                  icon: Icons.memory,
                  iconColor: AppColors.secondary,
                  title: 'RAM',
                  isAuto: _ramMb == null,
                  valueLabel: _ramMb == null
                      ? 'Auto — ${_fmtMb(_autoRamMb)} assigned to VM (device has ${_fmtMb(_maxRamMb)})'
                      : '${_fmtMb(_effectiveRamMb)} assigned to VM (device has ${_fmtMb(_maxRamMb)})',
                  onClearAuto: () => _saveRam(null),
                  child: _StepSlider(
                    value: _effectiveRamMb.clamp(512, _maxRamMb),
                    min: 512,
                    max: _maxRamMb,
                    step: 512,
                    onChanged: (v) => _saveRam(v),
                    labelFn: _fmtMb,
                  ),
                ),
                const SizedBox(height: 12),

                // ── Disk ──────────────────────────────────────────────────────
                _SettingCard(
                  icon: Icons.storage,
                  iconColor: AppColors.warning,
                  title: 'Disk Cap',
                  isAuto: _diskGb == null,
                  valueLabel: _diskGb == null
                      ? 'Auto — $_autoDiskGb GB virtual disk (base image size; ${_device?.freeStorageGb ?? 32} GB free on device)'
                      : '${_createdDiskGb(_effectiveDiskGb)} GB virtual disk (${_device?.freeStorageGb ?? 32} GB free on device)',
                  onClearAuto: () => _saveDisk(null, context),
                  note: (_diskGb != null && _createdDiskGb(_diskGb!) < _diskGb!)
                      ? 'Capped to ${_createdDiskGb(_diskGb!)} GB: free storage minus 2 GB'
                      : null,
                  child: _StepSlider(
                    value: _effectiveDiskGb.clamp(8, _maxDiskGb),
                    min: 8,
                    max: _maxDiskGb,
                    step: 1,
                    onChanged: (v) => _saveDisk(v, context),
                    labelFn: (v) => '$v GB',
                  ),
                ),
                const SizedBox(height: 8),
                _ResetStorageButton(
                  resetting: _resetting,
                  onReset: () => _resetStorage(vm),
                ),

                const SizedBox(height: 24),
                _SectionHeader(s.storageSharedFolder),
                const SizedBox(height: 8),
                _SettingCard(
                  icon: Icons.folder_shared,
                  iconColor: AppColors.primary,
                  title: 'Shared Folder',
                  isAuto: false,
                  valueLabel: _sdcardPath,
                  onClearAuto: () {},
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final (label, path) in _quickSdcardOptions)
                            ChoiceChip(
                              label: Text(label),
                              selected: _isPathSelected(path),
                              onSelected: (_) {
                                _customPathController.text = '';
                                _saveSdcardPath(path);
                              },
                            ),
                          ChoiceChip(
                            label: const Text('Custom'),
                            selected: !_isQuickPath(_sdcardPath),
                            onSelected: (_) {
                              if (_customPathController.text.isEmpty && !_isQuickPath(_sdcardPath)) {
                                _customPathController.text = _sdcardPath;
                              }
                              _pickFolder();
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      ElevatedButton.icon(
                        onPressed: _pickFolder,
                        icon: const Icon(Icons.folder_open, size: 18),
                        label: const Text('Open System File Manager'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.primary,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _customPathController,
                        style: const TextStyle(
                            color: Colors.white, fontSize: 13),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: '/storage/emulated/0/MyFolder',
                          hintStyle: const TextStyle(
                              color: Colors.white24, fontSize: 13),
                          filled: true,
                          fillColor: Colors.black26,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(6),
                            borderSide: BorderSide.none,
                          ),
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 10),
                          suffixIcon: TextButton(
                            onPressed: () => _saveSdcardPath(
                                _customPathController.text),
                            child: const Text('Set',
                                style: TextStyle(
                                    color: AppColors.primary,
                                    fontSize: 12)),
                          ),
                        ),
                        onSubmitted: (v) => _saveSdcardPath(v),
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        'Available to the VM at /mnt/sdcard. Requires '
                        'MANAGE_EXTERNAL_STORAGE.',
                        style: TextStyle(color: Colors.white38, fontSize: 11),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 24),
                _SectionHeader(s.packageMirror),
                const SizedBox(height: 8),
                Card(
                  color: AppColors.surface,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final (label, url) in ApkMirrors.options)
                              ChoiceChip(
                                label: Text(label),
                                selected: _apkMirror == url,
                                onSelected: (_) => _saveApkMirror(url),
                              ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        SelectableText(
                          _apkMirror,
                          style: const TextStyle(
                              color: Colors.white54, fontSize: 11, fontFamily: 'monospace'),
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          'Where apk downloads Alpine packages (always over https). '
                          'Applies on the next VM start.',
                          style: TextStyle(color: Colors.white38, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 24),
                _SectionHeader(s.security),
                const SizedBox(height: 8),
                const SshAccessCard(),
                const SizedBox(height: 12),
                Card(
                  color: AppColors.surface,
                  child: SwitchListTile(
                    value: _requireSignedCatalog,
                    onChanged: _saveRequireSigned,
                    secondary: const Icon(Icons.verified_user, color: AppColors.primary),
                    title: Text(s.requireSignedRecipes,
                        style: const TextStyle(color: Colors.white, fontSize: 14)),
                    subtitle: Text(
                      s.requireSignedRecipesDesc,
                      style: const TextStyle(color: Colors.white54, fontSize: 12),
                    ),
                  ),
                ),

                const SizedBox(height: 24),
                _SectionHeader(s.whenChangesApply),
                const SizedBox(height: 8),
                Card(
                  color: AppColors.surface,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: const [
                        _ChangeRow(Icons.play_arrow, 'vCPU & RAM',
                            'Next VM start'),
                        SizedBox(height: 8),
                        _ChangeRow(Icons.warning_amber_rounded, 'Disk Cap',
                            'After "Reset VM Storage" (clears all installed packages)'),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 24),
                _SectionHeader('About'),
                const SizedBox(height: 8),
                VmReleaseCard(appVersion: _version),
                const SizedBox(height: 32),
              ],
            ),
    );
  }

  static String _fmtMb(int mb) {
    if (mb < 1024) return '${mb}MB';
    if (mb % 1024 == 0) return '${mb ~/ 1024}GB';
    return '${(mb / 1024).toStringAsFixed(1)}GB';
  }
}

// ---------------------------------------------------------------------------
// Banner shown when VM is running
// ---------------------------------------------------------------------------

class _RestartBanner extends StatelessWidget {
  const _RestartBanner({required this.restarting, required this.onRestart});
  final bool restarting;
  final VoidCallback onRestart;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: AppColors.warning.withOpacity(0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.warning.withOpacity(0.4)),
      ),
      child: Row(
        children: [
          const Icon(Icons.info_outline, color: AppColors.warning, size: 18),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              'VM is running — restart to apply changes',
              style: TextStyle(color: AppColors.warning, fontSize: 13),
            ),
          ),
          const SizedBox(width: 8),
          restarting
              ? SizedBox(
                  width: 18, height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2,
                      color: AppColors.warning))
              : TextButton(
                  onPressed: onRestart,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    foregroundColor: AppColors.warning,
                  ),
                  child: const Text('Restart', style: TextStyle(fontSize: 12)),
                ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Reset storage button
// ---------------------------------------------------------------------------

class _ResetStorageButton extends StatelessWidget {
  const _ResetStorageButton({required this.resetting, required this.onReset});
  final bool resetting;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerRight,
      child: resetting
          ? const Padding(
              padding: EdgeInsets.symmetric(vertical: 6),
              child: SizedBox(
                width: 16, height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          : TextButton.icon(
              onPressed: onReset,
              icon: const Icon(Icons.delete_forever, size: 15,
                  color: AppColors.danger),
              label: Text(context.l10n.resetVmStorage,
                  style: const TextStyle(color: AppColors.danger, fontSize: 12)),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
    );
  }
}

// ---------------------------------------------------------------------------
// Slider widgets
// ---------------------------------------------------------------------------

class _IntSlider extends StatelessWidget {
  const _IntSlider({
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    required this.labelSuffix,
    required this.labelSuffixPlural,
  });

  final int value;
  final int min;
  final int max;
  final ValueChanged<int> onChanged;
  final String labelSuffix;
  final String labelSuffixPlural;

  @override
  Widget build(BuildContext context) {
    final divisions = max - min;
    return Column(
      children: [
        Slider(
          value: value.toDouble(),
          min: min.toDouble(),
          max: max.toDouble(),
          divisions: divisions > 0 ? divisions : 1,
          label: '$value ${value == 1 ? labelSuffix : labelSuffixPlural}',
          onChanged: (v) => onChanged(v.round()),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _tickLabel('$min'),
              _tickLabel('$max'),
            ],
          ),
        ),
      ],
    );
  }
}

class _StepSlider extends StatelessWidget {
  const _StepSlider({
    required this.value,
    required this.min,
    required this.max,
    required this.step,
    required this.onChanged,
    required this.labelFn,
  });

  final int value;
  final int min;
  final int max;
  final int step;
  final ValueChanged<int> onChanged;
  final String Function(int) labelFn;

  @override
  Widget build(BuildContext context) {
    final steps = (max - min) ~/ step;
    final sliderVal = ((value - min) / step).roundToDouble().clamp(0.0, steps.toDouble());
    return Column(
      children: [
        Slider(
          value: sliderVal,
          min: 0,
          max: steps.toDouble(),
          divisions: steps > 0 ? steps : 1,
          label: labelFn(min + sliderVal.round() * step),
          onChanged: (v) => onChanged(min + v.round() * step),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _tickLabel(labelFn(min)),
              if (steps >= 2) _tickLabel(labelFn(min + (steps ~/ 2) * step)),
              if (steps > 0 && max != min) _tickLabel(labelFn(max)),
            ],
          ),
        ),
      ],
    );
  }
}

Widget _tickLabel(String text) => Text(
      text,
      style: const TextStyle(color: Colors.white24, fontSize: 10),
    );

// ---------------------------------------------------------------------------
// Layout helpers
// ---------------------------------------------------------------------------

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Text(
        text.toUpperCase(),
        style: const TextStyle(
          color: Colors.white38,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 1.0,
        ),
      );
}

class _SettingCard extends StatelessWidget {
  const _SettingCard({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.isAuto,
    required this.valueLabel,
    required this.onClearAuto,
    required this.child,
    this.note,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final bool isAuto;
  final String valueLabel;
  final VoidCallback onClearAuto;
  final Widget child;
  final String? note;

  @override
  Widget build(BuildContext context) {
    return Card(
      color: AppColors.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: iconColor, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(title,
                      style: const TextStyle(
                          color: Colors.white, fontWeight: FontWeight.w600)),
                ),
                if (!isAuto)
                  TextButton(
                    onPressed: onClearAuto,
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text('Auto',
                        style: TextStyle(
                            color: AppColors.primary, fontSize: 12)),
                  ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              valueLabel,
              style: TextStyle(
                color: isAuto ? AppColors.secondary : Colors.white54,
                fontSize: 12,
              ),
            ),
            const SizedBox(height: 4),
            child,
            if (note != null)
              Padding(
                padding: const EdgeInsets.only(top: 4, bottom: 4),
                child: Text(note!,
                    style: const TextStyle(
                        color: AppColors.warning, fontSize: 11)),
              ),
          ],
        ),
      ),
    );
  }
}

class _ChangeRow extends StatelessWidget {
  const _ChangeRow(this.icon, this.label, this.desc);
  final IconData icon;
  final String label;
  final String desc;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 14, color: Colors.white38),
        const SizedBox(width: 8),
        Expanded(
          child: RichText(
            text: TextSpan(
              style: const TextStyle(fontSize: 12, height: 1.4),
              children: [
                TextSpan(
                    text: '$label  ',
                    style: const TextStyle(
                        color: Colors.white70,
                        fontWeight: FontWeight.w600)),
                TextSpan(
                    text: desc,
                    style: const TextStyle(color: Colors.white38)),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
