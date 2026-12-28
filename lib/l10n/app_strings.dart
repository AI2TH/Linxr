import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class AppLanguageOption {
  final String code;
  final String nativeName;
  final String englishName;

  const AppLanguageOption(this.code, this.nativeName, this.englishName);
}

const List<AppLanguageOption> kSupportedLanguages = [
  AppLanguageOption('system', 'System Default', 'System Default'),
  AppLanguageOption('en', 'English', 'English'),
  AppLanguageOption('zh', '简体中文', 'Simplified Chinese'),
  AppLanguageOption('ja', '日本語', 'Japanese'),
  AppLanguageOption('es', 'Español', 'Spanish'),
  AppLanguageOption('fr', 'Français', 'French'),
  AppLanguageOption('de', 'Deutsch', 'German'),
  AppLanguageOption('pt', 'Português', 'Portuguese'),
  AppLanguageOption('it', 'Italiano', 'Italian'),
];

class LocaleController extends ChangeNotifier {
  static const _prefKey = 'app_language';
  static const supportedCodes = {'en', 'zh', 'ja', 'es', 'fr', 'de', 'pt', 'it'};

  String _selectedCode = 'system';
  bool _loaded = false;

  LocaleController() {
    _load();
  }

  String get selectedCode => _selectedCode;
  bool get isLoaded => _loaded;

  String get effectiveCode {
    if (_selectedCode != 'system' && supportedCodes.contains(_selectedCode)) {
      return _selectedCode;
    }
    final sys = PlatformDispatcher.instance.locale.languageCode.toLowerCase();
    return supportedCodes.contains(sys) ? sys : 'en';
  }

  Locale? get materialLocale {
    if (_selectedCode == 'system') return null;
    if (_selectedCode == 'zh') return const Locale('zh', 'CN');
    return Locale(_selectedCode);
  }

  AppStrings get s => AppStrings.forCode(effectiveCode);

  String displayNameFor(String code) {
    if (code == 'system') return s.languageSystemDefault;
    for (final opt in kSupportedLanguages) {
      if (opt.code == code) return opt.nativeName;
    }
    return code;
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_prefKey);
      if (saved != null &&
          (saved == 'system' || supportedCodes.contains(saved)) &&
          saved != _selectedCode) {
        _selectedCode = saved;
      }
    } catch (_) {}
    _loaded = true;
    notifyListeners();
  }

  Future<void> setLanguage(String code) async {
    final normalized =
        (code == 'system' || supportedCodes.contains(code)) ? code : 'system';
    if (_selectedCode == normalized) return;
    _selectedCode = normalized;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefKey, normalized);
    } catch (_) {}
  }
}

extension L10nBuildContext on BuildContext {
  AppStrings get l10n => Provider.of<LocaleController>(this, listen: true).s;
}

class AppStrings {
  final String code;
  final Map<String, String> _t;

  const AppStrings._(this.code, this._t);

  static AppStrings forCode(String code) {
    final map = _translations[code] ?? _en;
    return AppStrings._(code, map);
  }

  String _get(String key) => _t[key] ?? _en[key] ?? key;

  String fmt(String key, Map<String, String> vars) {
    var out = _get(key);
    vars.forEach((k, v) => out = out.replaceAll('{$k}', v));
    return out;
  }

  // Navigation & App
  String get navHome => _get('navHome');
  String get navTerminal => _get('navTerminal');
  String get navContainers => _get('navContainers');
  String get navMarketplace => _get('navMarketplace');
  String get navFiles => _get('navFiles');
  String get navSettings => _get('navSettings');
  String get startupIssue => _get('startupIssue');

  // Common
  String get cancel => _get('cancel');
  String get close => _get('close');
  String get save => _get('save');
  String get delete => _get('delete');
  String get reset => _get('reset');
  String get copy => _get('copy');
  String get copied => _get('copied');
  String get paste => _get('paste');
  String get refresh => _get('refresh');
  String get retry => _get('retry');
  String get enable => _get('enable');
  String get dismiss => _get('dismiss');
  String get grant => _get('grant');
  String get setBtn => _get('setBtn');
  String get auto => _get('auto');
  String get connect => _get('connect');
  String get working => _get('working');
  String get details => _get('details');
  String get logs => _get('logs');
  String get manage => _get('manage');
  String get configure => _get('configure');
  String get launch => _get('launch');
  String get restart => _get('restart');

  // Home screen
  String get alpineVm => _get('alpineVm');
  String get statusRunning => _get('statusRunning');
  String get statusBooting => _get('statusBooting');
  String get statusStarting => _get('statusStarting');
  String get statusError => _get('statusError');
  String get statusStopped => _get('statusStopped');
  String get shellAccess => _get('shellAccess');
  String get shellAccessDesc => _get('shellAccessDesc');
  String get virtualDesktop => _get('virtualDesktop');
  String get startVmForGui => _get('startVmForGui');
  String get runningBadge => _get('runningBadge');
  String get stoppedBadge => _get('stoppedBadge');
  String get startDesktop => _get('startDesktop');
  String get startingDesktop => _get('startingDesktop');
  String get installDesktop => _get('installDesktop');
  String get startVm => _get('startVm');
  String get stopVm => _get('stopVm');
  String get bootingSshHint => _get('bootingSshHint');
  String get bootReadyHint => _get('bootReadyHint');
  String get systemVmLogs => _get('systemVmLogs');
  String get copyLogs => _get('copyLogs');
  String get clearLogs => _get('clearLogs');
  String get logsCopied => _get('logsCopied');
  String failedStartDesktop(String reason) =>
      fmt('failedStartDesktop', {'reason': reason});

  // Virtual Desktop screen
  String get desktopRunning => _get('desktopRunning');
  String get desktopStopped => _get('desktopStopped');
  String get desktopStarting => _get('desktopStarting');
  String get desktopFailed => _get('desktopFailed');
  String get readyToInstall => _get('readyToInstall');
  String get packagesReady => _get('packagesReady');
  String get openDesktopViewer => _get('openDesktopViewer');
  String get externalBrowser => _get('externalBrowser');
  String get stopDesktop => _get('stopDesktop');
  String get startVirtualDesktop => _get('startVirtualDesktop');
  String get installAndStartDesktop => _get('installAndStartDesktop');
  String get displayEnvSettings => _get('displayEnvSettings');
  String get canvasResolution => _get('canvasResolution');
  String get desktopEnvironment => _get('desktopEnvironment');
  String get lightweightTitle => _get('lightweightTitle');
  String get lightweightDesc => _get('lightweightDesc');
  String get fullDesktopTitle => _get('fullDesktopTitle');
  String get fullDesktopDesc => _get('fullDesktopDesc');
  String get quickLaunchApps => _get('quickLaunchApps');
  String get appBrowser => _get('appBrowser');
  String get appTerminal => _get('appTerminal');
  String get appFiles => _get('appFiles');
  String get appEditor => _get('appEditor');
  String get appCalculator => _get('appCalculator');
  String get connectionEndpoints => _get('connectionEndpoints');
  String get webNovncUrl => _get('webNovncUrl');
  String get nativeVncServer => _get('nativeVncServer');
  String get refreshStatus => _get('refreshStatus');
  String get openExternalBrowser => _get('openExternalBrowser');
  String get viewDesktopLog => _get('viewDesktopLog');
  String get virtualDesktopLog => _get('virtualDesktopLog');
  String get desktopLogCopied => _get('desktopLogCopied');

  // Terminal screen
  String get vmNotRunningBanner => _get('vmNotRunningBanner');
  String get copySelection => _get('copySelection');
  String get reconnect => _get('reconnect');
  String get connected => _get('connected');
  String get connecting => _get('connecting');
  String get disconnected => _get('disconnected');
  String get selectTextFirst => _get('selectTextFirst');

  // Containers screen
  String get portForwarding => _get('portForwarding');
  String get imagesBackup => _get('imagesBackup');
  String get runContainer => _get('runContainer');
  String get vmDockerNotReady => _get('vmDockerNotReady');
  String get fastTrackEngine => _get('fastTrackEngine');
  String get fastTrackSubtitle => _get('fastTrackSubtitle');
  String get standardDockerEngine => _get('standardDockerEngine');
  String get standardDockerSubtitle => _get('standardDockerSubtitle');
  String get browseMarketplace => _get('browseMarketplace');
  String get deleteContainer => _get('deleteContainer');
  String get restartPolicy => _get('restartPolicy');
  String get addCustomPort => _get('addCustomPort');
  String get copyIp => _get('copyIp');
  String get allowLanAccess => _get('allowLanAccess');

  // Marketplace screen
  String get addImportRecipe => _get('addImportRecipe');
  String get syncCommunityRecipes => _get('syncCommunityRecipes');
  String get createCustomRecipe => _get('createCustomRecipe');
  String get openUi => _get('openUi');
  String get openWebUi => _get('openWebUi');
  String get stopContainer => _get('stopContainer');
  String get exportRecipeJson => _get('exportRecipeJson');
  String get deleteCustomRecipe => _get('deleteCustomRecipe');
  String get deploy => _get('deploy');
  String get searchRecipesHint => _get('searchRecipesHint');

  // Files screen
  String get sharedFiles => _get('sharedFiles');
  String get openSystemManager => _get('openSystemManager');
  String get newFolder => _get('newFolder');
  String get newFile => _get('newFile');
  String get createFile => _get('createFile');
  String get deleteFile => _get('deleteFile');
  String get grantAccessSettings => _get('grantAccessSettings');
  String get allFilesAccessPrompt => _get('allFilesAccessPrompt');
  String get invalidFileName => _get('invalidFileName');

  // Settings & Widgets
  String get language => _get('language');
  String get languageDesc => _get('languageDesc');
  String get languageSystemDefault => _get('languageSystemDefault');
  String get chooseLanguage => _get('chooseLanguage');
  String get vmResources => _get('vmResources');
  String get storageSharedFolder => _get('storageSharedFolder');
  String get packageMirror => _get('packageMirror');
  String get packageMirrorDesc => _get('packageMirrorDesc');
  String get security => _get('security');
  String get whenChangesApply => _get('whenChangesApply');
  String get resetVmStorage => _get('resetVmStorage');
  String get resetStorageTitle => _get('resetStorageTitle');
  String get resetStorageBody => _get('resetStorageBody');
  String get storageResetDone => _get('storageResetDone');
  String get requireSignedRecipes => _get('requireSignedRecipes');
  String get requireSignedRecipesDesc => _get('requireSignedRecipesDesc');
  String get sshAccess => _get('sshAccess');
  String get passwordLabel => _get('passwordLabel');
  String get showPassword => _get('showPassword');
  String get hidePassword => _get('hidePassword');
  String get copyPassword => _get('copyPassword');
  String get rootPasswordCopied => _get('rootPasswordCopied');
  String get keyOnlyLogin => _get('keyOnlyLogin');
  String get keyOnlyConfirmTitle => _get('keyOnlyConfirmTitle');
  String get keyOnlyStartVmFirst => _get('keyOnlyStartVmFirst');
  String get readingVmVersions => _get('readingVmVersions');

  static const Map<String, Map<String, String>> _translations = {
    'en': _en,
    'zh': _zh,
    'ja': _ja,
    'es': _es,
    'fr': _fr,
    'de': _de,
    'pt': _pt,
    'it': _it,
  };

  static const Map<String, String> _en = {
    'navHome': 'Home',
    'navTerminal': 'Terminal',
    'navContainers': 'Containers',
    'navMarketplace': 'Marketplace',
    'navFiles': 'Files',
    'navSettings': 'Settings',
    'startupIssue': 'Linxr Encountered an Issue',
    'cancel': 'Cancel',
    'close': 'Close',
    'save': 'Save',
    'delete': 'Delete',
    'reset': 'Reset',
    'copy': 'Copy',
    'copied': 'Copied',
    'paste': 'Paste',
    'refresh': 'Refresh',
    'retry': 'Retry',
    'enable': 'Enable',
    'dismiss': 'Dismiss',
    'grant': 'Grant',
    'setBtn': 'Set',
    'auto': 'Auto',
    'connect': 'Connect',
    'working': 'Working...',
    'details': 'Details',
    'logs': 'Logs',
    'manage': 'Manage',
    'configure': 'Configure',
    'launch': 'Launch',
    'restart': 'Restart',
    'alpineVm': 'Alpine Linux VM',
    'statusRunning': 'Running',
    'statusBooting': 'Booting...',
    'statusStarting': 'Starting...',
    'statusError': 'Error',
    'statusStopped': 'Stopped',
    'shellAccess': 'Shell Access',
    'shellAccessDesc':
        'Use the Terminal tab for a built-in shell.\nExternal SSH clients can also connect:',
    'virtualDesktop': 'Virtual Desktop (GUI)',
    'startVmForGui': 'Start VM to launch Linux GUI on your phone',
    'runningBadge': 'RUNNING',
    'stoppedBadge': 'STOPPED',
    'startDesktop': 'Start Desktop',
    'startingDesktop': 'Starting Desktop...',
    'installDesktop': 'Install Desktop',
    'startVm': 'Start VM',
    'stopVm': 'Stop VM',
    'bootingSshHint': 'Booting — pinging SSH...',
    'bootReadyHint': 'Boot + SSH ready takes ~15–30 sec',
    'systemVmLogs': 'System & VM Logs',
    'copyLogs': 'Copy logs',
    'clearLogs': 'Clear logs',
    'logsCopied': 'Logs copied to clipboard',
    'failedStartDesktop': 'Failed to start Virtual Desktop: {reason}',
    'desktopRunning': 'Desktop Running',
    'desktopStopped': 'Desktop Stopped',
    'desktopStarting': 'Desktop Starting',
    'desktopFailed': 'Desktop Failed',
    'readyToInstall': 'Ready to Install',
    'packagesReady': 'Packages ready. Tap Start to boot your GUI.',
    'openDesktopViewer': 'Open Desktop Viewer',
    'externalBrowser': 'External Browser',
    'stopDesktop': 'Stop Desktop',
    'startVirtualDesktop': 'Start Virtual Desktop',
    'installAndStartDesktop': 'Install & Start Desktop',
    'displayEnvSettings': 'Display & Environment Settings',
    'canvasResolution': 'Canvas Resolution',
    'desktopEnvironment': 'Desktop Environment',
    'lightweightTitle': 'Lightweight (Openbox + Taskbar)',
    'lightweightDesc':
        'Ultra-fast (~15MB RAM). Tint2 panel, start menu, and taskbar.',
    'fullDesktopTitle': 'Full Desktop (XFCE4)',
    'fullDesktopDesc':
        'Dark desktop with Whisker Menu, Web Browser, files, and utilities.',
    'quickLaunchApps': 'Quick Launch Apps',
    'appBrowser': 'Browser',
    'appTerminal': 'Terminal',
    'appFiles': 'Files',
    'appEditor': 'Editor',
    'appCalculator': 'Calculator',
    'connectionEndpoints': 'Connection & Access Endpoints',
    'webNovncUrl': 'Web noVNC URL',
    'nativeVncServer': 'Native VNC Server',
    'refreshStatus': 'Refresh Status',
    'openExternalBrowser': 'Open in External Browser',
    'viewDesktopLog': 'View desktop log',
    'virtualDesktopLog': 'Virtual Desktop log',
    'desktopLogCopied': 'Desktop log copied',
    'vmNotRunningBanner': 'VM is not running. Start it from the Home tab.',
    'copySelection': 'Copy selection',
    'reconnect': 'Reconnect',
    'connected': 'Connected',
    'connecting': 'Connecting...',
    'disconnected': 'Disconnected',
    'selectTextFirst': 'Long-press and drag to select text first',
    'portForwarding': 'Port forwarding',
    'imagesBackup': 'Images & backup',
    'runContainer': 'Run container',
    'vmDockerNotReady': 'VM / Docker not ready',
    'fastTrackEngine': 'FastTrack OCI Engine',
    'fastTrackSubtitle':
        'crun + podman • Zero idle CPU/RAM overhead • Instant start',
    'standardDockerEngine': 'Standard Docker Daemon',
    'standardDockerSubtitle':
        'dockerd + containerd • Full Docker API compatibility • Higher CPU overhead',
    'browseMarketplace': 'Browse Marketplace',
    'deleteContainer': 'Delete Container',
    'restartPolicy': 'Restart policy',
    'addCustomPort': 'Add custom port',
    'copyIp': 'Copy IP',
    'allowLanAccess': 'Allow LAN access',
    'addImportRecipe': 'Add / Import Recipe',
    'syncCommunityRecipes':
        'Sync Community Recipes (AI2TH/linxr-marketplace)',
    'createCustomRecipe': 'Create Custom Recipe',
    'openUi': 'Open UI',
    'openWebUi': 'Open Web UI',
    'stopContainer': 'Stop Container',
    'exportRecipeJson': 'Export recipe as JSON',
    'deleteCustomRecipe': 'Delete custom recipe',
    'deploy': 'Deploy',
    'searchRecipesHint': 'Search apps, stacks, or tags...',
    'sharedFiles': 'Shared Files',
    'openSystemManager': 'Open in system manager',
    'newFolder': 'New Folder',
    'newFile': 'New File',
    'createFile': 'Create File',
    'deleteFile': 'Delete File',
    'grantAccessSettings': 'Grant Access in Settings',
    'allFilesAccessPrompt':
        'Please enable "All files access" in Settings to manage shared files',
    'invalidFileName': 'Invalid file name',
    'language': 'Language',
    'languageDesc': 'Choose app interface language',
    'languageSystemDefault': 'System Default',
    'chooseLanguage': 'App Language',
    'vmResources': 'VM resources',
    'storageSharedFolder': 'Shared folder',
    'packageMirror': 'Package mirror (apk)',
    'packageMirrorDesc':
        'Where apk downloads Alpine packages (always over https). Applies on the next VM start.',
    'security': 'Security',
    'whenChangesApply': 'When changes apply',
    'resetVmStorage': 'Reset VM Storage',
    'resetStorageTitle': 'Reset VM Storage?',
    'resetStorageBody':
        'This stops the VM and deletes the virtual disk.\n\n'
        'All installed packages and files will be lost. '
        'The new disk will be created with your current Disk Cap setting.',
    'storageResetDone':
        'Storage reset — start the VM to apply the new disk size',
    'requireSignedRecipes': 'Require signed community recipes',
    'requireSignedRecipesDesc':
        'Off: an unsigned AI2TH/linxr-marketplace catalog loads with a '
        'warning. On: only a catalog with a valid signature loads. '
        'A catalog with a bad signature is always rejected.',
    'sshAccess': 'SSH access',
    'passwordLabel': 'Password: ',
    'showPassword': 'Show password',
    'hidePassword': 'Hide password',
    'copyPassword': 'Copy password',
    'rootPasswordCopied': 'Root password copied',
    'keyOnlyLogin': 'Key-only login',
    'keyOnlyConfirmTitle': 'Key-only SSH login?',
    'keyOnlyStartVmFirst':
        'Start the VM first: the app creates its SSH key inside the VM.',
    'readingVmVersions': 'Reading versions from the VM…',
  };

  static const Map<String, String> _zh = {
    'navHome': '首页',
    'navTerminal': '终端',
    'navContainers': '容器',
    'navMarketplace': '应用市场',
    'navFiles': '文件',
    'navSettings': '设置',
    'startupIssue': 'Linxr 遇到问题',
    'cancel': '取消',
    'close': '关闭',
    'save': '保存',
    'delete': '删除',
    'reset': '重置',
    'copy': '复制',
    'copied': '已复制',
    'paste': '粘贴',
    'refresh': '刷新',
    'retry': '重试',
    'enable': '启用',
    'dismiss': '忽略',
    'grant': '授权',
    'setBtn': '设置',
    'auto': '自动',
    'connect': '连接',
    'working': '处理中...',
    'details': '详情',
    'logs': '日志',
    'manage': '管理',
    'configure': '配置',
    'launch': '启动',
    'restart': '重启',
    'alpineVm': 'Alpine Linux 虚拟机',
    'statusRunning': '运行中',
    'statusBooting': '正在启动...',
    'statusStarting': '启动中...',
    'statusError': '错误',
    'statusStopped': '已停止',
    'shellAccess': 'Shell 访问',
    'shellAccessDesc': '使用“终端”标签页打开内置 Shell。\n外部 SSH 客户端也可连接：',
    'virtualDesktop': '虚拟桌面 (GUI)',
    'startVmForGui': '启动虚拟机以在手机上运行 Linux 图形桌面',
    'runningBadge': '运行中',
    'stoppedBadge': '已停止',
    'startDesktop': '启动桌面',
    'startingDesktop': '正在启动桌面...',
    'installDesktop': '安装桌面',
    'startVm': '启动虚拟机',
    'stopVm': '停止虚拟机',
    'bootingSshHint': '正在启动 — 检测 SSH 连接中...',
    'bootReadyHint': '启动并就绪 SSH 约需 15–30 秒',
    'systemVmLogs': '系统与虚拟机日志',
    'copyLogs': '复制日志',
    'clearLogs': '清空日志',
    'logsCopied': '日志已复制到剪贴板',
    'failedStartDesktop': '启动虚拟桌面失败：{reason}',
    'desktopRunning': '桌面运行中',
    'desktopStopped': '桌面已停止',
    'desktopStarting': '正在启动桌面',
    'desktopFailed': '桌面启动失败',
    'readyToInstall': '准备安装',
    'packagesReady': '软件包已就绪，点击启动以进入图形界面。',
    'openDesktopViewer': '打开桌面视图',
    'externalBrowser': '外部浏览器',
    'stopDesktop': '停止桌面',
    'startVirtualDesktop': '启动虚拟桌面',
    'installAndStartDesktop': '安装并启动桌面',
    'displayEnvSettings': '显示与环境设置',
    'canvasResolution': '画布分辨率',
    'desktopEnvironment': '桌面环境',
    'lightweightTitle': '轻量桌面 (Openbox + 任务栏)',
    'lightweightDesc': '极速省内存 (~15MB RAM)。包含 Tint2 面板、开始菜单和任务栏。',
    'fullDesktopTitle': '完整桌面 (XFCE4)',
    'fullDesktopDesc': '深色桌面环境，内置 Whisker 菜单、浏览器、文件管理器和常用工具。',
    'quickLaunchApps': '快捷启动应用',
    'appBrowser': '浏览器',
    'appTerminal': '终端',
    'appFiles': '文件',
    'appEditor': '编辑器',
    'appCalculator': '计算器',
    'connectionEndpoints': '连接与访问地址',
    'webNovncUrl': 'Web noVNC 地址',
    'nativeVncServer': '原生 VNC 服务',
    'refreshStatus': '刷新状态',
    'openExternalBrowser': '在外部浏览器中打开',
    'viewDesktopLog': '查看桌面日志',
    'virtualDesktopLog': '虚拟桌面日志',
    'desktopLogCopied': '桌面日志已复制',
    'vmNotRunningBanner': '虚拟机未运行，请先从“首页”标签页启动。',
    'copySelection': '复制选中内容',
    'reconnect': '重新连接',
    'connected': '已连接',
    'connecting': '连接中...',
    'disconnected': '已断开',
    'selectTextFirst': '请先长按并拖动选择文本',
    'portForwarding': '端口转发',
    'imagesBackup': '镜像与备份',
    'runContainer': '运行容器',
    'vmDockerNotReady': '虚拟机或容器引擎未就绪',
    'fastTrackEngine': 'FastTrack OCI 引擎',
    'fastTrackSubtitle': 'crun + podman • 空闲零 CPU/内存占用 • 秒级启动',
    'standardDockerEngine': '标准 Docker 守护进程',
    'standardDockerSubtitle': 'dockerd + containerd • 完整 Docker API 兼容 • 更高 CPU 开销',
    'browseMarketplace': '浏览应用市场',
    'deleteContainer': '删除容器',
    'restartPolicy': '重启策略',
    'addCustomPort': '添加自定义端口',
    'copyIp': '复制 IP',
    'allowLanAccess': '允许局域网访问',
    'addImportRecipe': '添加 / 导入配方',
    'syncCommunityRecipes': '同步社区配方 (AI2TH/linxr-marketplace)',
    'createCustomRecipe': '创建自定义配方',
    'openUi': '打开界面',
    'openWebUi': '打开 Web 界面',
    'stopContainer': '停止容器',
    'exportRecipeJson': '导出为 JSON 配方',
    'deleteCustomRecipe': '删除自定义配方',
    'deploy': '部署',
    'searchRecipesHint': '搜索应用、技术栈或标签...',
    'sharedFiles': '共享文件',
    'openSystemManager': '在系统文件管理器中打开',
    'newFolder': '新建文件夹',
    'newFile': '新建文件',
    'createFile': '创建文件',
    'deleteFile': '删除文件',
    'grantAccessSettings': '在设置中授予权限',
    'allFilesAccessPrompt': '请在系统设置中开启“所有文件访问权限”以管理共享文件',
    'invalidFileName': '文件名无效',
    'language': '界面语言',
    'languageDesc': '选择应用界面显示语言',
    'languageSystemDefault': '跟随系统',
    'chooseLanguage': '选择语言',
    'vmResources': '虚拟机资源',
    'storageSharedFolder': '共享文件夹',
    'packageMirror': '软件包镜像源 (apk)',
    'packageMirrorDesc': 'apk 下载 Alpine 软件包的镜像地址（始终使用 HTTPS）。下次启动虚拟机时生效。',
    'security': '安全',
    'whenChangesApply': '更改生效时机',
    'resetVmStorage': '重置虚拟机磁盘',
    'resetStorageTitle': '确认重置虚拟机存储？',
    'resetStorageBody': '此操作将停止虚拟机并删除虚拟磁盘。\n\n所有已安装的软件包和文件都将丢失。新磁盘将按当前的磁盘上限设置创建。',
    'storageResetDone': '存储已重置 — 启动虚拟机以应用新的磁盘大小',
    'requireSignedRecipes': '要求社区配方经过签名',
    'requireSignedRecipesDesc':
        '关闭：加载未签名的 AI2TH/linxr-marketplace 目录时显示警告。开启：仅加载带有有效签名的目录。签名无效的目录将始终被拒绝。',
    'sshAccess': 'SSH 访问',
    'passwordLabel': '密码：',
    'showPassword': '显示密码',
    'hidePassword': '隐藏密码',
    'copyPassword': '复制密码',
    'rootPasswordCopied': 'Root 密码已复制',
    'keyOnlyLogin': '仅限密钥登录',
    'keyOnlyConfirmTitle': '启用仅限密钥的 SSH 登录？',
    'keyOnlyStartVmFirst': '请先启动虚拟机：应用会在虚拟机内创建其 SSH 密钥。',
    'readingVmVersions': '正在从虚拟机读取版本信息…',
  };

  static const Map<String, String> _ja = {
    'navHome': 'ホーム',
    'navTerminal': 'ターミナル',
    'navContainers': 'コンテナ',
    'navMarketplace': 'マーケット',
    'navFiles': 'ファイル',
    'navSettings': '設定',
    'startupIssue': 'Linxr で問題が発生しました',
    'cancel': 'キャンセル',
    'close': '閉じる',
    'save': '保存',
    'delete': '削除',
    'reset': 'リセット',
    'copy': 'コピー',
    'copied': 'コピーしました',
    'paste': '貼り付け',
    'refresh': '更新',
    'retry': '再試行',
    'enable': '有効化',
    'dismiss': '閉じる',
    'grant': '許可',
    'setBtn': '設定',
    'auto': '自動',
    'connect': '接続',
    'working': '処理中...',
    'details': '詳細',
    'logs': 'ログ',
    'manage': '管理',
    'configure': '設定',
    'launch': '起動',
    'restart': '再起動',
    'alpineVm': 'Alpine Linux VM',
    'statusRunning': '実行中',
    'statusBooting': '起動中...',
    'statusStarting': '開始中...',
    'statusError': 'エラー',
    'statusStopped': '停止中',
    'shellAccess': 'シェルアクセス',
    'shellAccessDesc': '内蔵シェルには「ターミナル」タブを使用してください。\n外部 SSH クライアントからも接続できます：',
    'virtualDesktop': '仮想デスクトップ (GUI)',
    'startVmForGui': 'VM を起動して Linux GUI を表示します',
    'runningBadge': '実行中',
    'stoppedBadge': '停止中',
    'startDesktop': 'デスクトップ開始',
    'startingDesktop': 'デスクトップ開始中...',
    'installDesktop': 'デスクトップ導入',
    'startVm': 'VM を起動',
    'stopVm': 'VM を停止',
    'bootingSshHint': '起動中 — SSH を確認しています...',
    'bootReadyHint': '起動と SSH 準備には約 15〜30 秒かかります',
    'systemVmLogs': 'システム＆VM ログ',
    'copyLogs': 'ログをコピー',
    'clearLogs': 'ログを消去',
    'logsCopied': 'ログをクリップボードにコピーしました',
    'failedStartDesktop': '仮想デスクトップの起動に失敗しました: {reason}',
    'desktopRunning': 'デスクトップ実行中',
    'desktopStopped': 'デスクトップ停止中',
    'desktopStarting': 'デスクトップ起動中',
    'desktopFailed': 'デスクトップエラー',
    'readyToInstall': 'インストール可能',
    'packagesReady': 'パッケージの準備が完了しました。「開始」を押してください。',
    'openDesktopViewer': 'デスクトップビューアを開く',
    'externalBrowser': '外部ブラウザ',
    'stopDesktop': 'デスクトップ停止',
    'startVirtualDesktop': '仮想デスクトップを開始',
    'installAndStartDesktop': '導入してデスクトップ開始',
    'displayEnvSettings': '画面と環境設定',
    'canvasResolution': '画面解像度',
    'desktopEnvironment': 'デスクトップ環境',
    'lightweightTitle': '軽量 (Openbox + タスクバー)',
    'lightweightDesc': '超高速 (~15MB RAM)。Tint2 パネルとスタートメニュー。',
    'fullDesktopTitle': 'フルデスクトップ (XFCE4)',
    'fullDesktopDesc': 'Whiskerメニュー、ブラウザ、ファイルマネージャ付きのダーク環境。',
    'quickLaunchApps': 'クイック起動アプリ',
    'appBrowser': 'ブラウザ',
    'appTerminal': 'ターミナル',
    'appFiles': 'ファイル',
    'appEditor': 'エディタ',
    'appCalculator': '電卓',
    'connectionEndpoints': '接続エンドポイント',
    'webNovncUrl': 'Web noVNC URL',
    'nativeVncServer': 'ネイティブ VNC サーバー',
    'refreshStatus': '状態を更新',
    'openExternalBrowser': '外部ブラウザで開く',
    'viewDesktopLog': 'デスクトップログを見る',
    'virtualDesktopLog': '仮想デスクトップログ',
    'desktopLogCopied': 'デスクトップログをコピーしました',
    'vmNotRunningBanner': 'VM が停止しています。ホームタブから起動してください。',
    'copySelection': '選択範囲をコピー',
    'reconnect': '再接続',
    'connected': '接続済み',
    'connecting': '接続中...',
    'disconnected': '未接続',
    'selectTextFirst': '長押し＆ドラッグでテキストを選択してください',
    'portForwarding': 'ポート転送',
    'imagesBackup': 'イメージとバックアップ',
    'runContainer': 'コンテナ実行',
    'vmDockerNotReady': 'VM / エンジン未準備',
    'fastTrackEngine': 'FastTrack OCI エンジン',
    'fastTrackSubtitle': 'crun + podman • アイドル時 CPU/RAM ゼロ • 即時起動',
    'standardDockerEngine': '標準 Docker デーモン',
    'standardDockerSubtitle': 'dockerd + containerd • 完全な Docker API 互換',
    'browseMarketplace': 'マーケットを見る',
    'deleteContainer': 'コンテナを削除',
    'restartPolicy': '再起動ポリシー',
    'addCustomPort': 'カスタムポート追加',
    'copyIp': 'IP をコピー',
    'allowLanAccess': 'LAN アクセスを許可',
    'addImportRecipe': 'レシピを追加 / インポート',
    'syncCommunityRecipes': 'コミュニティレシピ同期 (AI2TH/linxr-marketplace)',
    'createCustomRecipe': 'カスタムレシピ作成',
    'openUi': 'UI を開く',
    'openWebUi': 'Web UI を開く',
    'stopContainer': 'コンテナ停止',
    'exportRecipeJson': 'JSON としてエクスポート',
    'deleteCustomRecipe': 'カスタムレシピを削除',
    'deploy': 'デプロイ',
    'searchRecipesHint': 'アプリ・スタック・タグを検索...',
    'sharedFiles': '共有ファイル',
    'openSystemManager': 'システムファイラで開く',
    'newFolder': '新規フォルダ',
    'newFile': '新規ファイル',
    'createFile': 'ファイル作成',
    'deleteFile': 'ファイル削除',
    'grantAccessSettings': '設定でアクセス許可',
    'allFilesAccessPrompt': '共有ファイルを管理するには「すべてのファイルへのアクセス」を有効にしてください',
    'invalidFileName': '無効なファイル名です',
    'language': '言語',
    'languageDesc': 'アプリの表示言語を選択します',
    'languageSystemDefault': 'システム設定に従う',
    'chooseLanguage': 'アプリの言語',
    'vmResources': 'VM リソース',
    'storageSharedFolder': '共有フォルダ',
    'packageMirror': 'パッケージミラー (apk)',
    'packageMirrorDesc': 'Alpine パッケージの取得先（常に HTTPS）。次回 VM 起動時に適用されます。',
    'security': 'セキュリティ',
    'whenChangesApply': '変更の反映タイミング',
    'resetVmStorage': 'VM ストレージを初期化',
    'resetStorageTitle': 'VM ストレージを初期化しますか？',
    'resetStorageBody': 'VM を停止して仮想ディスクを削除します。\n\nインストールしたパッケージやファイルはすべて失われます。',
    'storageResetDone': 'ストレージをリセットしました — VM を起動すると新しい容量が適用されます',
    'requireSignedRecipes': '署名済みコミュニティレシピを必須にする',
    'requireSignedRecipesDesc': 'オフ：未署名カタログを警告付きで読み込みます。オン：有効な署名があるカタログのみ許可します。',
    'sshAccess': 'SSH アクセス',
    'passwordLabel': 'パスワード：',
    'showPassword': 'パスワードを表示',
    'hidePassword': 'パスワードを隠す',
    'copyPassword': 'パスワードをコピー',
    'rootPasswordCopied': 'Root パスワードをコピーしました',
    'keyOnlyLogin': '鍵認証のみ',
    'keyOnlyConfirmTitle': 'SSH を鍵認証のみにしますか？',
    'keyOnlyStartVmFirst': '先に VM を起動してください。VM 内に SSH 鍵を作成します。',
    'readingVmVersions': 'VM からバージョン情報を読み取っています…',
  };

  static const Map<String, String> _es = {
    'navHome': 'Inicio',
    'navTerminal': 'Terminal',
    'navContainers': 'Contenedores',
    'navMarketplace': 'Tienda',
    'navFiles': 'Archivos',
    'navSettings': 'Ajustes',
    'startupIssue': 'Linxr encontró un problema',
    'cancel': 'Cancelar',
    'close': 'Cerrar',
    'save': 'Guardar',
    'delete': 'Eliminar',
    'reset': 'Restablecer',
    'copy': 'Copiar',
    'copied': 'Copiado',
    'paste': 'Pegar',
    'refresh': 'Actualizar',
    'retry': 'Reintentar',
    'enable': 'Habilitar',
    'dismiss': 'Descartar',
    'grant': 'Conceder',
    'setBtn': 'Aplicar',
    'auto': 'Auto',
    'connect': 'Conectar',
    'working': 'Procesando...',
    'details': 'Detalles',
    'logs': 'Registros',
    'manage': 'Gestionar',
    'configure': 'Configurar',
    'launch': 'Abrir',
    'restart': 'Reiniciar',
    'alpineVm': 'VM Alpine Linux',
    'statusRunning': 'En ejecución',
    'statusBooting': 'Iniciando...',
    'statusStarting': 'Arrancando...',
    'statusError': 'Error',
    'statusStopped': 'Detenida',
    'shellAccess': 'Acceso Shell',
    'shellAccessDesc': 'Usa la pestaña Terminal para la consola integrada.\nTambién puedes conectar por SSH externo:',
    'virtualDesktop': 'Escritorio Virtual (GUI)',
    'startVmForGui': 'Inicia la VM para ejecutar Linux gráfico en tu teléfono',
    'runningBadge': 'ACTIVO',
    'stoppedBadge': 'DETENIDO',
    'startDesktop': 'Iniciar escritorio',
    'startingDesktop': 'Iniciando escritorio...',
    'installDesktop': 'Instalar escritorio',
    'startVm': 'Iniciar VM',
    'stopVm': 'Detener VM',
    'bootingSshHint': 'Arrancando — comprobando SSH...',
    'bootReadyHint': 'El arranque y SSH tardan ~15–30 s',
    'systemVmLogs': 'Registros del sistema y VM',
    'copyLogs': 'Copiar registros',
    'clearLogs': 'Limpiar registros',
    'logsCopied': 'Registros copiados al portapapeles',
    'failedStartDesktop': 'Error al iniciar el escritorio virtual: {reason}',
    'desktopRunning': 'Escritorio en ejecución',
    'desktopStopped': 'Escritorio detenido',
    'desktopStarting': 'Iniciando escritorio',
    'desktopFailed': 'Error de escritorio',
    'readyToInstall': 'Listo para instalar',
    'packagesReady': 'Paquetes listos. Pulsa Iniciar para abrir la GUI.',
    'openDesktopViewer': 'Abrir visor de escritorio',
    'externalBrowser': 'Navegador externo',
    'stopDesktop': 'Detener escritorio',
    'startVirtualDesktop': 'Iniciar escritorio virtual',
    'installAndStartDesktop': 'Instalar e iniciar escritorio',
    'displayEnvSettings': 'Pantalla y entorno',
    'canvasResolution': 'Resolución del lienzo',
    'desktopEnvironment': 'Entorno de escritorio',
    'lightweightTitle': 'Ligero (Openbox + Barra)',
    'lightweightDesc': 'Ultrarrápido (~15MB RAM). Panel Tint2 y menú inicio.',
    'fullDesktopTitle': 'Escritorio completo (XFCE4)',
    'fullDesktopDesc': 'Escritorio oscuro con menú Whisker, navegador, archivos y utilidades.',
    'quickLaunchApps': 'Acceso rápido a apps',
    'appBrowser': 'Navegador',
    'appTerminal': 'Terminal',
    'appFiles': 'Archivos',
    'appEditor': 'Editor',
    'appCalculator': 'Calculadora',
    'connectionEndpoints': 'Puntos de conexión',
    'webNovncUrl': 'URL web noVNC',
    'nativeVncServer': 'Servidor VNC nativo',
    'refreshStatus': 'Actualizar estado',
    'openExternalBrowser': 'Abrir en navegador externo',
    'viewDesktopLog': 'Ver registro de escritorio',
    'virtualDesktopLog': 'Registro de escritorio virtual',
    'desktopLogCopied': 'Registro de escritorio copiado',
    'vmNotRunningBanner': 'La VM no está activa. Iníciala desde Inicio.',
    'copySelection': 'Copiar selección',
    'reconnect': 'Reconectar',
    'connected': 'Conectado',
    'connecting': 'Conectando...',
    'disconnected': 'Desconectado',
    'selectTextFirst': 'Mantén pulsado y arrastra para seleccionar texto',
    'portForwarding': 'Redirección de puertos',
    'imagesBackup': 'Imágenes y respaldo',
    'runContainer': 'Ejecutar contenedor',
    'vmDockerNotReady': 'VM / motor no disponible',
    'fastTrackEngine': 'Motor OCI FastTrack',
    'fastTrackSubtitle': 'crun + podman • Cero consumo en reposo • Inicio instantáneo',
    'standardDockerEngine': 'Daemon Docker estándar',
    'standardDockerSubtitle': 'dockerd + containerd • Compatibilidad total Docker API',
    'browseMarketplace': 'Explorar tienda',
    'deleteContainer': 'Eliminar contenedor',
    'restartPolicy': 'Política de reinicio',
    'addCustomPort': 'Añadir puerto',
    'copyIp': 'Copiar IP',
    'allowLanAccess': 'Permitir acceso LAN',
    'addImportRecipe': 'Añadir / Importar receta',
    'syncCommunityRecipes': 'Sincronizar recetas comunitarias (AI2TH/linxr-marketplace)',
    'createCustomRecipe': 'Crear receta personalizada',
    'openUi': 'Abrir UI',
    'openWebUi': 'Abrir Web UI',
    'stopContainer': 'Detener contenedor',
    'exportRecipeJson': 'Exportar receta JSON',
    'deleteCustomRecipe': 'Eliminar receta',
    'deploy': 'Desplegar',
    'searchRecipesHint': 'Buscar apps, stacks o etiquetas...',
    'sharedFiles': 'Archivos compartidos',
    'openSystemManager': 'Abrir en gestor del sistema',
    'newFolder': 'Nueva carpeta',
    'newFile': 'Nuevo archivo',
    'createFile': 'Crear archivo',
    'deleteFile': 'Eliminar archivo',
    'grantAccessSettings': 'Dar acceso en Ajustes',
    'allFilesAccessPrompt': 'Habilita "Acceso a todos los archivos" en Ajustes',
    'invalidFileName': 'Nombre de archivo no válido',
    'language': 'Idioma',
    'languageDesc': 'Elige el idioma de la interfaz',
    'languageSystemDefault': 'Predeterminado del sistema',
    'chooseLanguage': 'Idioma de la aplicación',
    'vmResources': 'Recursos de la VM',
    'storageSharedFolder': 'Carpeta compartida',
    'packageMirror': 'Réplica de paquetes (apk)',
    'packageMirrorDesc': 'Servidor HTTPS para paquetes Alpine. Se aplica al reiniciar la VM.',
    'security': 'Seguridad',
    'whenChangesApply': 'Cuándo se aplican los cambios',
    'resetVmStorage': 'Restablecer almacenamiento VM',
    'resetStorageTitle': '¿Restablecer disco de la VM?',
    'resetStorageBody': 'Detiene la VM y borra el disco virtual.\n\nSe perderán todos los paquetes y archivos instalados.',
    'storageResetDone': 'Almacenamiento restablecido — inicia la VM para aplicar',
    'requireSignedRecipes': 'Exigir recetas comunitarias firmadas',
    'requireSignedRecipesDesc': 'Desactivado: carga catálogos sin firmar con aviso. Activado: solo permite firmas válidas.',
    'sshAccess': 'Acceso SSH',
    'passwordLabel': 'Contraseña: ',
    'showPassword': 'Mostrar contraseña',
    'hidePassword': 'Ocultar contraseña',
    'copyPassword': 'Copiar contraseña',
    'rootPasswordCopied': 'Contraseña root copiada',
    'keyOnlyLogin': 'Solo clave SSH',
    'keyOnlyConfirmTitle': '¿Usar solo clave SSH?',
    'keyOnlyStartVmFirst': 'Inicia primero la VM para generar su clave SSH.',
    'readingVmVersions': 'Leyendo versiones desde la VM…',
  };

  static const Map<String, String> _fr = {
    'navHome': 'Accueil',
    'navTerminal': 'Terminal',
    'navContainers': 'Conteneurs',
    'navMarketplace': 'Boutique',
    'navFiles': 'Fichiers',
    'navSettings': 'Paramètres',
    'startupIssue': 'Linxr a rencontré un problème',
    'cancel': 'Annuler',
    'close': 'Fermer',
    'save': 'Enregistrer',
    'delete': 'Supprimer',
    'reset': 'Réinitialiser',
    'copy': 'Copier',
    'copied': 'Copié',
    'paste': 'Coller',
    'refresh': 'Actualiser',
    'retry': 'Réessayer',
    'enable': 'Activer',
    'dismiss': 'Ignorer',
    'grant': 'Autoriser',
    'setBtn': 'Définir',
    'auto': 'Auto',
    'connect': 'Connecter',
    'working': 'En cours...',
    'details': 'Détails',
    'logs': 'Journaux',
    'manage': 'Gérer',
    'configure': 'Configurer',
    'launch': 'Lancer',
    'restart': 'Redémarrer',
    'alpineVm': 'VM Alpine Linux',
    'statusRunning': 'En cours',
    'statusBooting': 'Démarrage...',
    'statusStarting': 'Lancement...',
    'statusError': 'Erreur',
    'statusStopped': 'Arrêtée',
    'shellAccess': 'Accès Shell',
    'shellAccessDesc': 'Utilisez l’onglet Terminal pour le shell intégré.\nDes clients SSH externes peuvent aussi se connecter :',
    'virtualDesktop': 'Bureau Virtuel (GUI)',
    'startVmForGui': 'Démarrez la VM pour lancer Linux GUI sur votre téléphone',
    'runningBadge': 'ACTIF',
    'stoppedBadge': 'ARRÊTÉ',
    'startDesktop': 'Démarrer le bureau',
    'startingDesktop': 'Démarrage du bureau...',
    'installDesktop': 'Installer le bureau',
    'startVm': 'Démarrer la VM',
    'stopVm': 'Arrêter la VM',
    'bootingSshHint': 'Démarrage — test SSH en cours...',
    'bootReadyHint': 'Le démarrage + SSH prend ~15–30 s',
    'systemVmLogs': 'Journaux système & VM',
    'copyLogs': 'Copier journaux',
    'clearLogs': 'Effacer journaux',
    'logsCopied': 'Journaux copiés dans le presse-papiers',
    'failedStartDesktop': 'Échec du démarrage du bureau virtuel : {reason}',
    'desktopRunning': 'Bureau actif',
    'desktopStopped': 'Bureau arrêté',
    'desktopStarting': 'Démarrage du bureau',
    'desktopFailed': 'Échec du bureau',
    'readyToInstall': 'Prêt à installer',
    'packagesReady': 'Paquets prêts. Appuyez sur Démarrer pour lancer la GUI.',
    'openDesktopViewer': 'Ouvrir le bureau',
    'externalBrowser': 'Navigateur externe',
    'stopDesktop': 'Arrêter le bureau',
    'startVirtualDesktop': 'Démarrer le bureau virtuel',
    'installAndStartDesktop': 'Installer et démarrer',
    'displayEnvSettings': 'Affichage et environnement',
    'canvasResolution': 'Résolution',
    'desktopEnvironment': 'Environnement de bureau',
    'lightweightTitle': 'Léger (Openbox + Barre)',
    'lightweightDesc': 'Ultra-rapide (~15 Mo RAM). Panneau Tint2 et menu.',
    'fullDesktopTitle': 'Bureau complet (XFCE4)',
    'fullDesktopDesc': 'Bureau sombre complet avec menu Whisker, navigateur et fichiers.',
    'quickLaunchApps': 'Lancement rapide',
    'appBrowser': 'Navigateur',
    'appTerminal': 'Terminal',
    'appFiles': 'Fichiers',
    'appEditor': 'Éditeur',
    'appCalculator': 'Calculatrice',
    'connectionEndpoints': 'Points d’accès',
    'webNovncUrl': 'URL Web noVNC',
    'nativeVncServer': 'Serveur VNC natif',
    'refreshStatus': 'Actualiser le statut',
    'openExternalBrowser': 'Ouvrir dans un navigateur',
    'viewDesktopLog': 'Voir le journal bureau',
    'virtualDesktopLog': 'Journal du bureau virtuel',
    'desktopLogCopied': 'Journal du bureau copié',
    'vmNotRunningBanner': 'La VM est arrêtée. Démarrez-la depuis Accueil.',
    'copySelection': 'Copier la sélection',
    'reconnect': 'Reconnecter',
    'connected': 'Connecté',
    'connecting': 'Connexion...',
    'disconnected': 'Déconnecté',
    'selectTextFirst': 'Appuyez longuement et faites glisser pour sélectionner',
    'portForwarding': 'Redirection de ports',
    'imagesBackup': 'Images et sauvegarde',
    'runContainer': 'Exécuter un conteneur',
    'vmDockerNotReady': 'VM / moteur non prêt',
    'fastTrackEngine': 'Moteur OCI FastTrack',
    'fastTrackSubtitle': 'crun + podman • Zéro CPU au repos • Démarrage instantané',
    'standardDockerEngine': 'Daemon Docker standard',
    'standardDockerSubtitle': 'dockerd + containerd • Compatibilité complète API Docker',
    'browseMarketplace': 'Parcourir la boutique',
    'deleteContainer': 'Supprimer le conteneur',
    'restartPolicy': 'Politique de redémarrage',
    'addCustomPort': 'Ajouter un port',
    'copyIp': 'Copier IP',
    'allowLanAccess': 'Autoriser l’accès LAN',
    'addImportRecipe': 'Ajouter / Importer recette',
    'syncCommunityRecipes': 'Synchroniser les recettes (AI2TH/linxr-marketplace)',
    'createCustomRecipe': 'Créer une recette',
    'openUi': 'Ouvrir UI',
    'openWebUi': 'Ouvrir Web UI',
    'stopContainer': 'Arrêter le conteneur',
    'exportRecipeJson': 'Exporter en JSON',
    'deleteCustomRecipe': 'Supprimer la recette',
    'deploy': 'Déployer',
    'searchRecipesHint': 'Rechercher applis, stacks ou tags...',
    'sharedFiles': 'Fichiers partagés',
    'openSystemManager': 'Ouvrir dans le gestionnaire système',
    'newFolder': 'Nouveau dossier',
    'newFile': 'Nouveau fichier',
    'createFile': 'Créer fichier',
    'deleteFile': 'Supprimer fichier',
    'grantAccessSettings': 'Autoriser dans Paramètres',
    'allFilesAccessPrompt': 'Activez « Accès à tous les fichiers » dans Paramètres',
    'invalidFileName': 'Nom de fichier invalide',
    'language': 'Langue',
    'languageDesc': 'Choisir la langue de l’interface',
    'languageSystemDefault': 'Système par défaut',
    'chooseLanguage': 'Langue de l’application',
    'vmResources': 'Ressources VM',
    'storageSharedFolder': 'Dossier partagé',
    'packageMirror': 'Miroir de paquets (apk)',
    'packageMirrorDesc': 'Source HTTPS des paquets Alpine. Appliqué au prochain démarrage.',
    'security': 'Sécurité',
    'whenChangesApply': 'Application des changements',
    'resetVmStorage': 'Réinitialiser le stockage VM',
    'resetStorageTitle': 'Réinitialiser le disque VM ?',
    'resetStorageBody': 'Arrête la VM et supprime le disque virtuel.\n\nTous les paquets et fichiers seront perdus.',
    'storageResetDone': 'Stockage réinitialisé — démarrez la VM pour appliquer',
    'requireSignedRecipes': 'Exiger des recettes signées',
    'requireSignedRecipesDesc': 'Désactivé : charge les catalogues non signés avec un avertissement. Activé : signature valide requise.',
    'sshAccess': 'Accès SSH',
    'passwordLabel': 'Mot de passe : ',
    'showPassword': 'Afficher',
    'hidePassword': 'Masquer',
    'copyPassword': 'Copier le mot de passe',
    'rootPasswordCopied': 'Mot de passe root copié',
    'keyOnlyLogin': 'Clé SSH uniquement',
    'keyOnlyConfirmTitle': 'Connexion SSH par clé uniquement ?',
    'keyOnlyStartVmFirst': 'Démarrez d’abord la VM pour créer sa clé SSH.',
    'readingVmVersions': 'Lecture des versions de la VM…',
  };

  static const Map<String, String> _de = {
    'navHome': 'Start',
    'navTerminal': 'Terminal',
    'navContainers': 'Container',
    'navMarketplace': 'Marktplatz',
    'navFiles': 'Dateien',
    'navSettings': 'Einstellungen',
    'startupIssue': 'Linxr hat ein Problem festgestellt',
    'cancel': 'Abbrechen',
    'close': 'Schließen',
    'save': 'Speichern',
    'delete': 'Löschen',
    'reset': 'Zurücksetzen',
    'copy': 'Kopieren',
    'copied': 'Kopiert',
    'paste': 'Einfügen',
    'refresh': 'Aktualisieren',
    'retry': 'Erneut versuchen',
    'enable': 'Aktivieren',
    'dismiss': 'Verwerfen',
    'grant': 'Erlauben',
    'setBtn': 'Setzen',
    'auto': 'Auto',
    'connect': 'Verbinden',
    'working': 'Arbeitet...',
    'details': 'Details',
    'logs': 'Protokolle',
    'manage': 'Verwalten',
    'configure': 'Konfigurieren',
    'launch': 'Starten',
    'restart': 'Neustarten',
    'alpineVm': 'Alpine Linux VM',
    'statusRunning': 'Läuft',
    'statusBooting': 'Bootet...',
    'statusStarting': 'Startet...',
    'statusError': 'Fehler',
    'statusStopped': 'Gestoppt',
    'shellAccess': 'Shell-Zugriff',
    'shellAccessDesc': 'Nutze den Tab Terminal für die integrierte Shell.\nExterne SSH-Clients können sich ebenfalls verbinden:',
    'virtualDesktop': 'Virtueller Desktop (GUI)',
    'startVmForGui': 'VM starten, um Linux-GUI auf dem Telefon zu öffnen',
    'runningBadge': 'AKTIV',
    'stoppedBadge': 'GESTOPPT',
    'startDesktop': 'Desktop starten',
    'startingDesktop': 'Desktop startet...',
    'installDesktop': 'Desktop installieren',
    'startVm': 'VM starten',
    'stopVm': 'VM stoppen',
    'bootingSshHint': 'Bootet — prüfe SSH...',
    'bootReadyHint': 'Start + SSH dauert ca. 15–30 Sek.',
    'systemVmLogs': 'System- & VM-Logs',
    'copyLogs': 'Logs kopieren',
    'clearLogs': 'Logs leeren',
    'logsCopied': 'Logs in Zwischenablage kopiert',
    'failedStartDesktop': 'Virtueller Desktop konnte nicht gestartet werden: {reason}',
    'desktopRunning': 'Desktop läuft',
    'desktopStopped': 'Desktop gestoppt',
    'desktopStarting': 'Desktop startet',
    'desktopFailed': 'Desktop fehlgeschlagen',
    'readyToInstall': 'Bereit zur Installation',
    'packagesReady': 'Pakete bereit. Tippe auf Start.',
    'openDesktopViewer': 'Desktop-Ansicht öffnen',
    'externalBrowser': 'Externer Browser',
    'stopDesktop': 'Desktop stoppen',
    'startVirtualDesktop': 'Virtuellen Desktop starten',
    'installAndStartDesktop': 'Installieren & starten',
    'displayEnvSettings': 'Anzeige & Umgebung',
    'canvasResolution': 'Auflösung',
    'desktopEnvironment': 'Desktop-Umgebung',
    'lightweightTitle': 'Leichtgewicht (Openbox)',
    'lightweightDesc': 'Ultraschnell (~15MB RAM). Tint2-Leiste und Startmenü.',
    'fullDesktopTitle': 'Voller Desktop (XFCE4)',
    'fullDesktopDesc': 'Dunkler Linux-Desktop mit Whisker-Menü, Browser und Dateimanager.',
    'quickLaunchApps': 'Schnellstart-Apps',
    'appBrowser': 'Browser',
    'appTerminal': 'Terminal',
    'appFiles': 'Dateien',
    'appEditor': 'Editor',
    'appCalculator': 'Rechner',
    'connectionEndpoints': 'Verbindungs-Endpunkte',
    'webNovncUrl': 'Web noVNC-URL',
    'nativeVncServer': 'Nativer VNC-Server',
    'refreshStatus': 'Status aktualisieren',
    'openExternalBrowser': 'Im externen Browser öffnen',
    'viewDesktopLog': 'Desktop-Log ansehen',
    'virtualDesktopLog': 'Virtuelles Desktop-Log',
    'desktopLogCopied': 'Desktop-Log kopiert',
    'vmNotRunningBanner': 'VM läuft nicht. Starte sie im Tab Start.',
    'copySelection': 'Auswahl kopieren',
    'reconnect': 'Neu verbinden',
    'connected': 'Verbunden',
    'connecting': 'Verbinde...',
    'disconnected': 'Getrennt',
    'selectTextFirst': 'Gedrückt halten und ziehen, um Text zu wählen',
    'portForwarding': 'Portweiterleitung',
    'imagesBackup': 'Images & Sicherung',
    'runContainer': 'Container ausführen',
    'vmDockerNotReady': 'VM / Engine nicht bereit',
    'fastTrackEngine': 'FastTrack OCI-Engine',
    'fastTrackSubtitle': 'crun + podman • Keine Leerlauf-Last • Sofortstart',
    'standardDockerEngine': 'Standard Docker-Daemon',
    'standardDockerSubtitle': 'dockerd + containerd • Volle Docker API-Kompatibilität',
    'browseMarketplace': 'Marktplatz öffnen',
    'deleteContainer': 'Container löschen',
    'restartPolicy': 'Neustart-Richtlinie',
    'addCustomPort': 'Port hinzufügen',
    'copyIp': 'IP kopieren',
    'allowLanAccess': 'LAN-Zugriff erlauben',
    'addImportRecipe': 'Rezept hinzufügen / importieren',
    'syncCommunityRecipes': 'Community-Rezepte synchronisieren',
    'createCustomRecipe': 'Eigenes Rezept erstellen',
    'openUi': 'UI öffnen',
    'openWebUi': 'Web-UI öffnen',
    'stopContainer': 'Container stoppen',
    'exportRecipeJson': 'Als JSON exportieren',
    'deleteCustomRecipe': 'Rezept löschen',
    'deploy': 'Bereitstellen',
    'searchRecipesHint': 'Apps, Stacks oder Tags suchen...',
    'sharedFiles': 'Geteilte Dateien',
    'openSystemManager': 'Im System-Dateimanager öffnen',
    'newFolder': 'Neuer Ordner',
    'newFile': 'Neue Datei',
    'createFile': 'Datei erstellen',
    'deleteFile': 'Datei löschen',
    'grantAccessSettings': 'Zugriff in Einstellungen erteilen',
    'allFilesAccessPrompt': 'Aktiviere „Zugriff auf alle Dateien“ in den Einstellungen',
    'invalidFileName': 'Ungültiger Dateiname',
    'language': 'Sprache',
    'languageDesc': 'Sprache der Benutzeroberfläche wählen',
    'languageSystemDefault': 'Systemstandard',
    'chooseLanguage': 'App-Sprache',
    'vmResources': 'VM-Ressourcen',
    'storageSharedFolder': 'Geteilter Ordner',
    'packageMirror': 'Paket-Spiegel (apk)',
    'packageMirrorDesc': 'HTTPS-Mirror für Alpine-Pakete. Gilt beim nächsten VM-Start.',
    'security': 'Sicherheit',
    'whenChangesApply': 'Wann Änderungen gelten',
    'resetVmStorage': 'VM-Speicher zurücksetzen',
    'resetStorageTitle': 'VM-Speicher zurücksetzen?',
    'resetStorageBody': 'Stoppt die VM und löscht das virtuelle Laufwerk.\n\nAlle installierten Pakete und Dateien gehen verloren.',
    'storageResetDone': 'Speicher zurückgesetzt — VM starten zum Anwenden',
    'requireSignedRecipes': 'Signierte Community-Rezepte verlangen',
    'requireSignedRecipesDesc': 'Aus: Unsignierte Kataloge mit Warnung laden. An: Nur gültige Signaturen.',
    'sshAccess': 'SSH-Zugriff',
    'passwordLabel': 'Passwort: ',
    'showPassword': 'Passwort zeigen',
    'hidePassword': 'Passwort verbergen',
    'copyPassword': 'Passwort kopieren',
    'rootPasswordCopied': 'Root-Passwort kopiert',
    'keyOnlyLogin': 'Nur SSH-Schlüssel',
    'keyOnlyConfirmTitle': 'Anmeldung nur mit SSH-Schlüssel?',
    'keyOnlyStartVmFirst': 'Starte zuerst die VM, um den SSH-Schlüssel zu erzeugen.',
    'readingVmVersions': 'Lese Versionen aus der VM…',
  };

  static const Map<String, String> _pt = {
    'navHome': 'Início',
    'navTerminal': 'Terminal',
    'navContainers': 'Contêineres',
    'navMarketplace': 'Loja',
    'navFiles': 'Arquivos',
    'navSettings': 'Ajustes',
    'startupIssue': 'O Linxr encontrou um problema',
    'cancel': 'Cancelar',
    'close': 'Fechar',
    'save': 'Salvar',
    'delete': 'Excluir',
    'reset': 'Redefinir',
    'copy': 'Copiar',
    'copied': 'Copiado',
    'paste': 'Colar',
    'refresh': 'Atualizar',
    'retry': 'Tentar novamente',
    'enable': 'Ativar',
    'dismiss': 'Dispensar',
    'grant': 'Conceder',
    'setBtn': 'Definir',
    'auto': 'Auto',
    'connect': 'Conectar',
    'working': 'Processando...',
    'details': 'Detalhes',
    'logs': 'Registros',
    'manage': 'Gerenciar',
    'configure': 'Configurar',
    'launch': 'Abrir',
    'restart': 'Reiniciar',
    'alpineVm': 'VM Alpine Linux',
    'statusRunning': 'Em execução',
    'statusBooting': 'Inicializando...',
    'statusStarting': 'Iniciando...',
    'statusError': 'Erro',
    'statusStopped': 'Parada',
    'shellAccess': 'Acesso Shell',
    'shellAccessDesc': 'Use a aba Terminal para o shell integrado.\nClientes SSH externos também podem conectar:',
    'virtualDesktop': 'Área de Trabalho Virtual (GUI)',
    'startVmForGui': 'Inicie a VM para executar Linux gráfico no celular',
    'runningBadge': 'ATIVO',
    'stoppedBadge': 'PARADO',
    'startDesktop': 'Iniciar desktop',
    'startingDesktop': 'Iniciando desktop...',
    'installDesktop': 'Instalar desktop',
    'startVm': 'Iniciar VM',
    'stopVm': 'Parar VM',
    'bootingSshHint': 'Inicializando — verificando SSH...',
    'bootReadyHint': 'Boot + SSH leva ~15–30 seg',
    'systemVmLogs': 'Logs do sistema e VM',
    'copyLogs': 'Copiar logs',
    'clearLogs': 'Limpar logs',
    'logsCopied': 'Logs copiados para a área de transferência',
    'failedStartDesktop': 'Falha ao iniciar o desktop virtual: {reason}',
    'desktopRunning': 'Desktop ativo',
    'desktopStopped': 'Desktop parado',
    'desktopStarting': 'Iniciando desktop',
    'desktopFailed': 'Falha no desktop',
    'readyToInstall': 'Pronto para instalar',
    'packagesReady': 'Pacotes prontos. Toque em Iniciar.',
    'openDesktopViewer': 'Abrir visualizador',
    'externalBrowser': 'Navegador externo',
    'stopDesktop': 'Parar desktop',
    'startVirtualDesktop': 'Iniciar desktop virtual',
    'installAndStartDesktop': 'Instalar e iniciar',
    'displayEnvSettings': 'Tela e ambiente',
    'canvasResolution': 'Resolução',
    'desktopEnvironment': 'Ambiente gráfico',
    'lightweightTitle': 'Leve (Openbox + Barra)',
    'lightweightDesc': 'Ultrarrápido (~15MB RAM). Painel Tint2 e menu.',
    'fullDesktopTitle': 'Desktop completo (XFCE4)',
    'fullDesktopDesc': 'Desktop escuro com menu Whisker, navegador, arquivos e utilitários.',
    'quickLaunchApps': 'Aplicativos rápidos',
    'appBrowser': 'Navegador',
    'appTerminal': 'Terminal',
    'appFiles': 'Arquivos',
    'appEditor': 'Editor',
    'appCalculator': 'Calculadora',
    'connectionEndpoints': 'Endereços de acesso',
    'webNovncUrl': 'URL web noVNC',
    'nativeVncServer': 'Servidor VNC nativo',
    'refreshStatus': 'Atualizar status',
    'openExternalBrowser': 'Abrir no navegador externo',
    'viewDesktopLog': 'Ver log do desktop',
    'virtualDesktopLog': 'Log do desktop virtual',
    'desktopLogCopied': 'Log do desktop copiado',
    'vmNotRunningBanner': 'A VM não está rodando. Inicie na aba Início.',
    'copySelection': 'Copiar seleção',
    'reconnect': 'Reconectar',
    'connected': 'Conectado',
    'connecting': 'Conectando...',
    'disconnected': 'Desconectado',
    'selectTextFirst': 'Pressione e arraste para selecionar texto',
    'portForwarding': 'Redirecionamento de portas',
    'imagesBackup': 'Imagens e backup',
    'runContainer': 'Executar contêiner',
    'vmDockerNotReady': 'VM / motor não pronto',
    'fastTrackEngine': 'Motor OCI FastTrack',
    'fastTrackSubtitle': 'crun + podman • Zero uso em espera • Início instantâneo',
    'standardDockerEngine': 'Daemon Docker padrão',
    'standardDockerSubtitle': 'dockerd + containerd • Compatibilidade total Docker API',
    'browseMarketplace': 'Explorar loja',
    'deleteContainer': 'Excluir contêiner',
    'restartPolicy': 'Política de reinício',
    'addCustomPort': 'Adicionar porta',
    'copyIp': 'Copiar IP',
    'allowLanAccess': 'Permitir acesso LAN',
    'addImportRecipe': 'Adicionar / Importar receita',
    'syncCommunityRecipes': 'Sincronizar receitas da comunidade',
    'createCustomRecipe': 'Criar receita',
    'openUi': 'Abrir UI',
    'openWebUi': 'Abrir Web UI',
    'stopContainer': 'Parar contêiner',
    'exportRecipeJson': 'Exportar JSON',
    'deleteCustomRecipe': 'Excluir receita',
    'deploy': 'Implantar',
    'searchRecipesHint': 'Buscar apps, stacks ou tags...',
    'sharedFiles': 'Arquivos compartilhados',
    'openSystemManager': 'Abrir no gerenciador do sistema',
    'newFolder': 'Nova pasta',
    'newFile': 'Novo arquivo',
    'createFile': 'Criar arquivo',
    'deleteFile': 'Excluir arquivo',
    'grantAccessSettings': 'Conceder acesso nos Ajustes',
    'allFilesAccessPrompt': 'Ative "Acesso a todos os arquivos" nos Ajustes',
    'invalidFileName': 'Nome de arquivo inválido',
    'language': 'Idioma',
    'languageDesc': 'Escolha o idioma da interface',
    'languageSystemDefault': 'Padrão do sistema',
    'chooseLanguage': 'Idioma do aplicativo',
    'vmResources': 'Recursos da VM',
    'storageSharedFolder': 'Pasta compartilhada',
    'packageMirror': 'Espelho de pacotes (apk)',
    'packageMirrorDesc': 'Servidor HTTPS dos pacotes Alpine. Aplica no próximo início da VM.',
    'security': 'Segurança',
    'whenChangesApply': 'Quando as alterações aplicam',
    'resetVmStorage': 'Redefinir disco da VM',
    'resetStorageTitle': 'Redefinir disco da VM?',
    'resetStorageBody': 'Para a VM e apaga o disco virtual.\n\nTodos os pacotes e arquivos instalados serão perdidos.',
    'storageResetDone': 'Armazenamento redefinido — inicie a VM para aplicar',
    'requireSignedRecipes': 'Exigir receitas assinadas',
    'requireSignedRecipesDesc': 'Desativado: carrega catálogos sem assinatura com aviso. Ativado: exige assinatura válida.',
    'sshAccess': 'Acesso SSH',
    'passwordLabel': 'Senha: ',
    'showPassword': 'Mostrar senha',
    'hidePassword': 'Ocultar senha',
    'copyPassword': 'Copiar senha',
    'rootPasswordCopied': 'Senha root copiada',
    'keyOnlyLogin': 'Apenas chave SSH',
    'keyOnlyConfirmTitle': 'Login SSH apenas com chave?',
    'keyOnlyStartVmFirst': 'Inicie a VM primeiro para gerar a chave SSH.',
    'readingVmVersions': 'Lendo versões da VM…',
  };

  static const Map<String, String> _it = {
    'navHome': 'Home',
    'navTerminal': 'Terminale',
    'navContainers': 'Container',
    'navMarketplace': 'Market',
    'navFiles': 'File',
    'navSettings': 'Impostazioni',
    'startupIssue': 'Linxr ha riscontrato un problema',
    'cancel': 'Annulla',
    'close': 'Chiudi',
    'save': 'Salva',
    'delete': 'Elimina',
    'reset': 'Ripristina',
    'copy': 'Copia',
    'copied': 'Copiato',
    'paste': 'Incolla',
    'refresh': 'Aggiorna',
    'retry': 'Riprova',
    'enable': 'Abilita',
    'dismiss': 'Chiudi',
    'grant': 'Consenti',
    'setBtn': 'Imposta',
    'auto': 'Auto',
    'connect': 'Connetti',
    'working': 'In corso...',
    'details': 'Dettagli',
    'logs': 'Log',
    'manage': 'Gestisci',
    'configure': 'Configura',
    'launch': 'Avvia',
    'restart': 'Riavvia',
    'alpineVm': 'VM Alpine Linux',
    'statusRunning': 'In esecuzione',
    'statusBooting': 'Avvio...',
    'statusStarting': 'In avvio...',
    'statusError': 'Errore',
    'statusStopped': 'Fermata',
    'shellAccess': 'Accesso Shell',
    'shellAccessDesc': 'Usa la scheda Terminale per la shell integrata.\nAnche client SSH esterni possono connettersi:',
    'virtualDesktop': 'Desktop Virtuale (GUI)',
    'startVmForGui': 'Avvia la VM per eseguire Linux GUI sul telefono',
    'runningBadge': 'ATTIVO',
    'stoppedBadge': 'FERMO',
    'startDesktop': 'Avvia desktop',
    'startingDesktop': 'Avvio desktop...',
    'installDesktop': 'Installa desktop',
    'startVm': 'Avvia VM',
    'stopVm': 'Ferma VM',
    'bootingSshHint': 'Avvio — controllo SSH...',
    'bootReadyHint': 'Avvio + SSH richiede ~15–30 sec',
    'systemVmLogs': 'Log di sistema e VM',
    'copyLogs': 'Copia log',
    'clearLogs': 'Cancella log',
    'logsCopied': 'Log copiati negli appunti',
    'failedStartDesktop': 'Avvio desktop virtuale fallito: {reason}',
    'desktopRunning': 'Desktop attivo',
    'desktopStopped': 'Desktop fermo',
    'desktopStarting': 'Avvio desktop',
    'desktopFailed': 'Desktop non riuscito',
    'readyToInstall': 'Pronto per installare',
    'packagesReady': 'Pacchetti pronti. Tocca Avvia.',
    'openDesktopViewer': 'Apri visualizzatore',
    'externalBrowser': 'Browser esterno',
    'stopDesktop': 'Ferma desktop',
    'startVirtualDesktop': 'Avvia desktop virtuale',
    'installAndStartDesktop': 'Installa e avvia',
    'displayEnvSettings': 'Schermo e ambiente',
    'canvasResolution': 'Risoluzione',
    'desktopEnvironment': 'Ambiente desktop',
    'lightweightTitle': 'Leggero (Openbox + Barra)',
    'lightweightDesc': 'Ultrarapido (~15MB RAM). Pannello Tint2 e menu.',
    'fullDesktopTitle': 'Desktop completo (XFCE4)',
    'fullDesktopDesc': 'Desktop scuro con menu Whisker, browser, file e utilità.',
    'quickLaunchApps': 'Avvio rapido app',
    'appBrowser': 'Browser',
    'appTerminal': 'Terminale',
    'appFiles': 'File',
    'appEditor': 'Editor',
    'appCalculator': 'Calcolatrice',
    'connectionEndpoints': 'Endpoint di connessione',
    'webNovncUrl': 'URL web noVNC',
    'nativeVncServer': 'Server VNC nativo',
    'refreshStatus': 'Aggiorna stato',
    'openExternalBrowser': 'Apri nel browser esterno',
    'viewDesktopLog': 'Vedi log desktop',
    'virtualDesktopLog': 'Log desktop virtuale',
    'desktopLogCopied': 'Log desktop copiato',
    'vmNotRunningBanner': 'La VM non è in esecuzione. Avviala dalla scheda Home.',
    'copySelection': 'Copia selezione',
    'reconnect': 'Riconnetti',
    'connected': 'Connesso',
    'connecting': 'Connessione...',
    'disconnected': 'Disconnesso',
    'selectTextFirst': 'Tieni premuto e trascina per selezionare testo',
    'portForwarding': 'Inoltro porte',
    'imagesBackup': 'Immagini e backup',
    'runContainer': 'Esegui container',
    'vmDockerNotReady': 'VM / motore non pronto',
    'fastTrackEngine': 'Motore OCI FastTrack',
    'fastTrackSubtitle': 'crun + podman • Zero carico inattivo • Avvio istantaneo',
    'standardDockerEngine': 'Daemon Docker standard',
    'standardDockerSubtitle': 'dockerd + containerd • Piena compatibilità API Docker',
    'browseMarketplace': 'Esplora market',
    'deleteContainer': 'Elimina container',
    'restartPolicy': 'Politica di riavvio',
    'addCustomPort': 'Aggiungi porta',
    'copyIp': 'Copia IP',
    'allowLanAccess': 'Consenti accesso LAN',
    'addImportRecipe': 'Aggiungi / Importa ricetta',
    'syncCommunityRecipes': 'Sincronizza ricette della community',
    'createCustomRecipe': 'Crea ricetta',
    'openUi': 'Apri UI',
    'openWebUi': 'Apri Web UI',
    'stopContainer': 'Ferma container',
    'exportRecipeJson': 'Esporta JSON',
    'deleteCustomRecipe': 'Elimina ricetta',
    'deploy': 'Distribuisci',
    'searchRecipesHint': 'Cerca app, stack o tag...',
    'sharedFiles': 'File condivisi',
    'openSystemManager': 'Apri nel gestore file di sistema',
    'newFolder': 'Nuova cartella',
    'newFile': 'Nuovo file',
    'createFile': 'Crea file',
    'deleteFile': 'Elimina file',
    'grantAccessSettings': 'Consenti in Impostazioni',
    'allFilesAccessPrompt': 'Abilita "Accesso a tutti i file" nelle Impostazioni',
    'invalidFileName': 'Nome file non valido',
    'language': 'Lingua',
    'languageDesc': 'Scegli la lingua dell’interfaccia',
    'languageSystemDefault': 'Predefinito di sistema',
    'chooseLanguage': 'Lingua dell’app',
    'vmResources': 'Risorse VM',
    'storageSharedFolder': 'Cartella condivisa',
    'packageMirror': 'Mirror pacchetti (apk)',
    'packageMirrorDesc': 'Server HTTPS per pacchetti Alpine. Applicato al prossimo avvio.',
    'security': 'Sicurezza',
    'whenChangesApply': 'Quando si applicano le modifiche',
    'resetVmStorage': 'Ripristina archivio VM',
    'resetStorageTitle': 'Ripristinare il disco VM?',
    'resetStorageBody': 'Arresta la VM ed elimina il disco virtuale.\n\nTutti i pacchetti e i file installati andranno persi.',
    'storageResetDone': 'Archivio ripristinato — avvia la VM per applicare',
    'requireSignedRecipes': 'Richiedi ricette firmate',
    'requireSignedRecipesDesc': 'Disattivato: carica cataloghi non firmati con avviso. Attivato: solo firme valide.',
    'sshAccess': 'Accesso SSH',
    'passwordLabel': 'Password: ',
    'showPassword': 'Mostra password',
    'hidePassword': 'Nascondi password',
    'copyPassword': 'Copia password',
    'rootPasswordCopied': 'Password root copiata',
    'keyOnlyLogin': 'Solo chiave SSH',
    'keyOnlyConfirmTitle': 'Accesso SSH solo con chiave?',
    'keyOnlyStartVmFirst': 'Avvia prima la VM per creare la chiave SSH.',
    'readingVmVersions': 'Lettura versioni dalla VM…',
  };
}
