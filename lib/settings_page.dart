import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'log_page.dart';
import 'mpv.dart';
import 'screenshots_page.dart';
import 'store.dart';
import 'ui_theme.dart';

const Map<String, int> _kTextColors = {
  '白色': 0xFFFFFFFF,
  '黄色': 0xFFFFFF00,
  '青色': 0xFF00FFFF,
  '绿色': 0xFF00FF00,
  '橙色': 0xFFFFA500,
  '粉色': 0xFFFF69B4,
  '红色': 0xFFFF4040,
  '紫色': 0xFFB266FF,
};

const Map<String, int> _kOutlineColors = {
  '黑色': 0xFF000000,
  '深灰': 0xFF333333,
  '白色': 0xFFFFFFFF,
  '蓝色': 0xFF1E40FF,
  '棕色': 0xFF6B3A1E,
};

const String _kLicensePdfUrl =
    'https://github.com/jiangdongzhi4869/maku/blob/main/assets/licenses/MiSans_LICENSE.pdf';

const Map<String, String> _kHwdecLabels = {
  'auto-safe': '自动安全',
  'mediacodec': 'MediaCodec 硬件',
  'mediacodec-copy': 'MediaCodec 复制',
  'no': 'FFmpeg 软件',
};

const Map<String, String> _kAudioDecodeLabels = {
  'auto': '自动',
  'ffmpeg': 'FFmpeg 软解',
  'spdif': 'SPDIF 直通',
};

const String _kAppVersion = '2.0.0';

const Map<String, String> _kThumbStrategyLabels = {
  'first': '首帧',
  'position': '特定位置的帧',
  'hybrid': '混合（智能）',
};

const List<int> _kThumbPositionOptions = [
  5, 10, 15, 20, 25, 30, 33, 40, 50, 60, 70, 80, 90,
];

/// Settings groups; tapping a group opens its own page.
enum _SettingsGroup {
  library('视频库', '缩略图生成策略、取帧位置、隐藏视频扫描'),
  history('播放历史记忆', '进度、音量、亮度、倍速、字幕轨、音轨'),
  screenshot('截图', '存放位置、缩略图预览与多选删除'),
  player('播放器', '控件自动隐藏、解码方式、快速定位'),
  gesture('手势', '双击、长按、滑动'),
  subtitle('字幕', '自动加载字幕、字体、字号与描边样式'),
  interp('插帧与超分', '启用插帧 2×、超分辨率、全尺寸画布、帧率角标'),
  about('关于 Maku', '版本信息、MiSans 字体许可');

  const _SettingsGroup(this.title, this.summary);

  final String title;
  final String summary;
}

/// A permission / feature that has to be enabled manually (checked through
/// the native `permissionStatus` channel call).
class _PendingFeature {
  const _PendingFeature(this.key, this.icon, this.title, this.desc);

  final String key;
  final IconData icon;
  final String title;
  final String desc;
}

const List<_PendingFeature> _kPendingFeatures = [
  _PendingFeature(
    'video',
    Icons.video_library_outlined,
    '读取视频权限',
    '扫描并显示手机里的视频；未开启时首页看不到本地视频',
  ),
  _PendingFeature(
    'pip',
    Icons.picture_in_picture_alt,
    '画中画权限',
    '播放时把视频缩到桌面小窗里继续播放',
  ),
  _PendingFeature(
    'allFiles',
    Icons.folder_open_outlined,
    '所有文件访问权限',
    '「显示隐藏视频」需要它来扫描 .nomedia 文件夹和以 . 开头的隐藏文件',
  ),
  _PendingFeature(
    'localNetwork',
    Icons.lan_outlined,
    '本地网络权限',
    '访问同一局域网中的 SMB / WebDAV / FTP / IPTV 等网络源；Android 17 起需要授权本地网络',
  ),
];

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => SettingsPageState();
}

class SettingsPageState extends State<SettingsPage> with WidgetsBindingObserver {
  Map<String, bool>? _status;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    refreshPermissions();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) refreshPermissions();
  }

  /// Re-reads which manual permissions / features are still disabled.
  Future<void> refreshPermissions() async {
    try {
      final s = await MakuMpv.instance.permissionStatus();
      if (mounted) setState(() => _status = s);
    } catch (_) {}
  }

  List<_PendingFeature> get _missingFeatures => [
        for (final f in _kPendingFeatures)
          if (_status?[f.key] == false) f,
      ];

  Future<void> _dismissBanner() async {
    MakuStore.instance.featureBannerDismissed = true;
    setState(() {});
    await MakuStore.instance.saveFeatureBannerDismissed();
  }

  Future<void> _showPendingDialog() async {
    final missing = _missingFeatures;
    if (missing.isEmpty) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _PendingFeaturesDialog(initial: missing),
    );
    if (mounted) refreshPermissions();
  }

  Widget _buildBanner(BuildContext context, List<_PendingFeature> missing) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
      child: Material(
        color: cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 2, 2),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '有 ${missing.length} 项功能未开启',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
                ),
              ),
              IconButton(
                tooltip: '查看未开启的功能',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.error_outline, color: cs.primary, size: 22),
                onPressed: _showPendingDialog,
              ),
              IconButton(
                tooltip: '不再提示',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.close, color: cs.onSurfaceVariant, size: 20),
                onPressed: _dismissBanner,
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openGroup(_SettingsGroup group) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => group == _SettingsGroup.screenshot
            ? const ScreenshotsPage()
            : _SettingsGroupPage(group: group),
      ),
    );
  }

  void _openPrivacy() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const _PermissionsPage()),
    );
  }

  Widget _sectionLabel(BuildContext context, String title, [String? hint]) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 14, 4, 7),
      child: Row(
        children: [
          Text(
            title,
            style: TextStyle(
              color: MakuColors.muted(context),
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.45,
            ),
          ),
          const Spacer(),
          if (hint != null)
            Text(hint, style: TextStyle(color: MakuColors.muted(context), fontSize: 10.5)),
        ],
      ),
    );
  }

  Widget _card(BuildContext context, List<Widget> children) {
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) {
        rows.add(Container(
          height: 1,
          margin: const EdgeInsets.only(left: 56, right: 13),
          color: MakuColors.outline(context),
        ));
      }
      rows.add(children[i]);
    }
    return Material(
      color: MakuColors.card(context),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: MakuColors.outline(context)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: rows),
    );
  }

  Widget _row(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    VoidCallback? onTap,
    Widget? trailing,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
        child: Row(
          children: [
            MakuIconBadge(icon, size: 32),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: MakuColors.text(context),
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: MakuColors.muted(context),
                      fontSize: 11,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
            if (trailing != null) Padding(padding: const EdgeInsets.only(left: 8), child: trailing),
            const SizedBox(width: 3),
            Icon(Icons.chevron_right, size: 18, color: MakuColors.muted(context).withValues(alpha: 0.65)),
          ],
        ),
      ),
    );
  }

  Widget _appearanceCard(BuildContext context) {
    return ValueListenableBuilder<String>(
      valueListenable: MakuStore.instance.themeMode,
      builder: (context, mode, _) {
        Widget seg(String value, IconData icon, String label) {
          final active = mode == value;
          return Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => MakuStore.instance.setThemeMode(value),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                height: 34,
                decoration: BoxDecoration(
                  color: active ? MakuColors.card(context) : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                  boxShadow: active
                      ? [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: MakuColors.isDark(context) ? 0.28 : 0.10,
                            ),
                            blurRadius: 8,
                            offset: const Offset(0, 2),
                          ),
                        ]
                      : null,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      icon,
                      size: 15,
                      color: active ? MakuColors.accentStrong(context) : MakuColors.muted(context),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                        color: active ? MakuColors.accentStrong(context) : MakuColors.muted(context),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        return Container(
          padding: const EdgeInsets.fromLTRB(13, 13, 13, 14),
          decoration: MakuColors.cardDecoration(context, radius: 20),
          child: Column(
            children: [
              Row(
                children: [
                  MakuIconBadge(Icons.brightness_6_outlined, size: 32),
                  const SizedBox(width: 10),
                  Text(
                    '主题',
                    style: TextStyle(
                      color: MakuColors.text(context),
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Text(
                    '跟随系统 / 浅色 / 深色',
                    style: TextStyle(color: MakuColors.muted(context), fontSize: 10.5),
                  ),
                ],
              ),
              const SizedBox(height: 11),
              Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: MakuColors.cardAlt(context),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: MakuColors.outline(context)),
                ),
                child: Row(
                  children: [
                    seg('system', Icons.contrast, '跟随系统'),
                    const SizedBox(width: 5),
                    seg('light', Icons.light_mode_outlined, '浅色'),
                    const SizedBox(width: 5),
                    seg('dark', Icons.dark_mode_outlined, '深色'),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final missing = _missingFeatures;
    final showBanner =
        _status != null && !MakuStore.instance.featureBannerDismissed && missing.isNotEmpty;
    return Scaffold(
      backgroundColor: MakuColors.pageBg(context),
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 4, 2, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Maku $_kAppVersion',
                    style: TextStyle(
                      color: MakuColors.muted(context),
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.45,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '设置',
                    style: TextStyle(
                      color: MakuColors.text(context),
                      fontSize: 27,
                      fontWeight: FontWeight.w700,
                      height: 1.15,
                    ),
                  ),
                ],
              ),
            ),
            if (showBanner) _buildBanner(context, missing),
            _sectionLabel(context, '外观', '实时生效'),
            _appearanceCard(context),
            _sectionLabel(context, '播放', '播放器、手势、字幕与插帧/超分'),
            _card(context, [
              _row(context,
                  icon: Icons.tune,
                  title: '播放器',
                  subtitle: '控件自动隐藏、解码方式、快速定位',
                  onTap: () => _openGroup(_SettingsGroup.player)),
              _row(context,
                  icon: Icons.touch_app_outlined,
                  title: '手势',
                  subtitle: '双击、长按、滑动',
                  onTap: () => _openGroup(_SettingsGroup.gesture)),
              _row(context,
                  icon: Icons.subtitles_outlined,
                  title: '字幕',
                  subtitle: '自动加载字幕、字体、字号与描边样式',
                  onTap: () => _openGroup(_SettingsGroup.subtitle)),
              _row(context,
                  icon: Icons.auto_awesome_motion_outlined,
                  title: '插帧与超分',
                  subtitle: '启用插帧 2×、超分辨率、全尺寸画布、帧率角标',
                  onTap: () => _openGroup(_SettingsGroup.interp)),
            ]),
            _sectionLabel(context, '媒体库', '扫描、记录与截图'),
            _card(context, [
              _row(context,
                  icon: Icons.video_library_outlined,
                  title: '视频库',
                  subtitle: '缩略图生成策略、取帧位置、隐藏视频扫描',
                  onTap: () => _openGroup(_SettingsGroup.library)),
              _row(context,
                  icon: Icons.history,
                  title: '播放历史记忆',
                  subtitle: '进度、音量、亮度、倍速、字幕轨、音轨',
                  onTap: () => _openGroup(_SettingsGroup.history)),
              _row(context,
                  icon: Icons.image_outlined,
                  title: '截图',
                  subtitle: '存放位置、缩略图预览与多选删除',
                  onTap: () => _openGroup(_SettingsGroup.screenshot)),
            ]),
            _sectionLabel(context, '关于'),
            _card(context, [
              _row(context,
                  icon: Icons.shield_outlined,
                  title: '隐私与权限',
                  subtitle: '权限用途、本地数据存储与网络访问说明',
                  onTap: _openPrivacy),
              _row(context,
                  icon: Icons.article_outlined,
                  title: '错误日志',
                  subtitle: '内置模块的警告与错误，可复制用于反馈',
                  onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(builder: (_) => const LogsPage()),
                      )),
              _row(context,
                  icon: Icons.info_outline,
                  title: '关于 Maku',
                  subtitle: '版本信息、MiSans 字体许可',
                  trailing: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: MakuColors.accentSoft(context),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      _kAppVersion,
                      style: TextStyle(
                        color: MakuColors.accentStrong(context),
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  onTap: () => _openGroup(_SettingsGroup.about)),
            ]),
          ],
        ),
      ),
    );
  }
}

/// Dialog opened from the exclamation mark of the settings banner: lists the
/// manual permissions that are still off, each with a "去开启" button, and
/// updates itself after returning from the system screen.
class _PendingFeaturesDialog extends StatefulWidget {
  const _PendingFeaturesDialog({required this.initial});

  final List<_PendingFeature> initial;

  @override
  State<_PendingFeaturesDialog> createState() => _PendingFeaturesDialogState();
}

class _PendingFeaturesDialogState extends State<_PendingFeaturesDialog>
    with WidgetsBindingObserver {
  late List<_PendingFeature> _items = widget.initial;
  String? _busyKey;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    try {
      final s = await MakuMpv.instance.permissionStatus();
      if (!mounted) return;
      setState(() {
        _items = [
          for (final f in _kPendingFeatures)
            if (s[f.key] == false) f,
        ];
      });
    } catch (_) {}
  }

  Future<void> _open(_PendingFeature item) async {
    if (_busyKey != null) return;
    setState(() => _busyKey = item.key);
    try {
      await MakuMpv.instance.openPermissionSetting(item.key);
    } catch (_) {}
    if (!mounted) return;
    setState(() => _busyKey = null);
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return AlertDialog(
      title: const Text('需要手动开启的功能'),
      content: SizedBox(
        width: double.maxFinite,
        child: _items.isEmpty
            ? Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  '需要的权限都已开启',
                  style: theme.textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
                ),
              )
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final item in _items)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(
                          children: [
                            Icon(item.icon, color: cs.primary, size: 22),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    item.title,
                                    style: theme.textTheme.bodyLarge
                                        ?.copyWith(fontWeight: FontWeight.w600),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    item.desc,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: cs.onSurfaceVariant,
                                      height: 1.35,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            FilledButton.tonal(
                              onPressed: _busyKey == null ? () => _open(item) : null,
                              style: FilledButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(horizontal: 12),
                              ),
                              child: const Text('去开启'),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

class _SettingsGroupPage extends StatefulWidget {
  const _SettingsGroupPage({required this.group});

  final _SettingsGroup group;

  @override
  State<_SettingsGroupPage> createState() => _SettingsGroupPageState();
}

class _SettingsGroupPageState extends State<_SettingsGroupPage> {
  HistorySettings get _h => MakuStore.instance.settings;
  PlayerSettings get _p => MakuStore.instance.player;
  LibrarySettings get _lib => MakuStore.instance.library;
  SubtitleSettings get _s => _p.sub;

  /// Distinct FontLoader family for the imported third-party font, so the
  /// preview renders with the actual glyphs instead of the bundled MiSans.
  String? _customPreviewFamily;

  @override
  void initState() {
    super.initState();
    if (_usingCustomFont) _loadCustomPreviewFont();
  }

  bool get _usingCustomFont =>
      _s.fontFamily != 'MiSans' &&
      _s.customFontFamily == _s.fontFamily &&
      _s.customFontPath != null;

  Future<bool> _loadCustomPreviewFont() async {
    final path = _s.customFontPath;
    if (path == null || path.isEmpty || !_usingCustomFont) {
      if (mounted) setState(() => _customPreviewFamily = null);
      return false;
    }
    try {
      final file = File(path);
      if (!await file.exists()) {
        if (mounted) setState(() => _customPreviewFamily = null);
        return false;
      }
      final bytes = await file.readAsBytes();
      final family = 'MakuCustomPreview${DateTime.now().microsecondsSinceEpoch}';
      final loader = FontLoader(family)
        ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
      await loader.load();
      if (!mounted) return false;
      setState(() => _customPreviewFamily = family);
      return true;
    } catch (_) {
      if (mounted) setState(() => _customPreviewFamily = null);
      return false;
    }
  }

  String get _fontLabel {
    if (_s.fontFamily == 'MiSans') return 'MiSans（内置）';
    return _s.customFontName ?? _s.fontFamily;
  }

  Future<void> _pickFont() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('字幕字体'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.of(ctx).pop('MiSans'),
            child: Row(
              children: [
                Icon(
                  _s.fontFamily == 'MiSans'
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  size: 20,
                ),
                const SizedBox(width: 12),
                const Text('MiSans（内置）'),
              ],
            ),
          ),
          if (_s.customFontFamily != null && _s.customFontFamily!.isNotEmpty)
            SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(_s.customFontFamily),
              child: Row(
                children: [
                  Icon(
                    _s.fontFamily == _s.customFontFamily
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: 20,
                  ),
                  const SizedBox(width: 12),
                  Flexible(
                    child: Text(
                      '${_s.customFontName ?? _s.customFontFamily}（第三方）',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.of(ctx).pop('__load__'),
            child: const Row(
              children: [
                Icon(Icons.folder_open, size: 20),
                SizedBox(width: 12),
                Text('加载第三方字体…'),
              ],
            ),
          ),
        ],
      ),
    );
    if (choice == null || !mounted) return;
    if (choice != '__load__') {
      _update(() => _s.fontFamily = choice);
      if (_usingCustomFont) await _loadCustomPreviewFont();
      return;
    }
    try {
      final info = await MakuMpv.instance.pickFontFile();
      if (info == null || !mounted) return;
      final family = info['family'] ?? '';
      final path = info['path'] ?? '';
      final name = info['name'] ?? family;
      if (family.isEmpty || path.isEmpty) return;
      setState(() {
        _s.customFontFamily = family;
        _s.customFontName = name;
        _s.customFontPath = path;
        _s.fontFamily = family;
      });
      await MakuStore.instance.saveSettings();
      final loaded = await _loadCustomPreviewFont();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            loaded
                ? '已加载字体：$name（$family）'
                : '已设置字体：$name（$family），预览加载失败',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      final msg = e is PlatformException ? (e.message ?? e.code) : '$e';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('加载字体失败：$msg')),
      );
    }
  }

  void _update(VoidCallback change) {
    setState(change);
    MakuStore.instance.saveSettings();
  }

  void _updateLibrary(VoidCallback change) {
    setState(change);
    MakuStore.instance.saveLibrary();
  }

  Future<T?> _pickRaw<T>({
    required String title,
    required T current,
    required List<T> options,
    required String Function(T) label,
    Widget Function(T)? leading,
  }) {
    return showModalBottomSheet<T>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.72),
        decoration: BoxDecoration(
          color: MakuColors.card(ctx),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border(top: BorderSide(color: MakuColors.outline(ctx))),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 8),
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: MakuColors.outlineStrong(ctx),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 8),
                child: Text(
                  title,
                  style: TextStyle(
                    color: MakuColors.text(ctx),
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 12),
                  children: [
                    for (final o in options)
                      Builder(builder: (ctx2) {
                        final selected = o == current;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 2),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: () => Navigator.of(ctx).pop(o),
                            child: Container(
                              constraints: const BoxConstraints(minHeight: 44),
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              decoration: BoxDecoration(
                                color: selected ? MakuColors.accentSoft(ctx) : Colors.transparent,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    selected
                                        ? Icons.radio_button_checked
                                        : Icons.radio_button_unchecked,
                                    size: 18,
                                    color: selected
                                        ? MakuColors.accent(ctx)
                                        : MakuColors.outlineStrong(ctx),
                                  ),
                                  const SizedBox(width: 10),
                                  if (leading != null) ...[leading(o), const SizedBox(width: 8)],
                                  Expanded(
                                    child: Text(
                                      label(o),
                                      style: TextStyle(
                                        color: selected
                                            ? MakuColors.accentStrong(ctx)
                                            : MakuColors.text(ctx),
                                        fontSize: 13,
                                        fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                                      ),
                                    ),
                                  ),
                                  if (selected)
                                    Icon(Icons.check, size: 17, color: MakuColors.accentStrong(ctx)),
                                ],
                              ),
                            ),
                          ),
                        );
                      }),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _pick<T>({
    required String title,
    required T current,
    required List<T> options,
    required String Function(T) label,
    required void Function(T) onPicked,
    Widget Function(T)? leading,
    bool library = false,
  }) async {
    final picked = await _pickRaw<T>(
      title: title,
      current: current,
      options: options,
      label: label,
      leading: leading,
    );
    if (picked == null) return;
    if (library) {
      _updateLibrary(() => onPicked(picked));
    } else {
      _update(() => onPicked(picked));
    }
  }

  Future<void> _openUrl(String url) async {
    try {
      await MakuMpv.instance.openUrl(url);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('无法打开链接：$e')));
      }
    }
  }

  Widget _swatch(int argb) => Container(
        width: 18,
        height: 18,
        decoration: BoxDecoration(
          color: Color(argb),
          shape: BoxShape.circle,
          border: Border.all(color: Colors.grey.withValues(alpha: 0.7)),
        ),
      );

  String _colorLabel(Map<String, int> map, int value) {
    for (final e in map.entries) {
      if (e.value == value) return e.key;
    }
    return '#${value.toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}';
  }

  String _num(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);

  Widget _colorTrailing(int argb, Map<String, int> names) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [_swatch(argb), const SizedBox(width: 8), Text(_colorLabel(names, argb))],
    );
  }

  Widget _subtitleStyleSection() {
    return Column(
      children: [
        ListTile(
          title: const Text('字体'),
          trailing: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 180),
            child: Text(_fontLabel, overflow: TextOverflow.ellipsis),
          ),
          onTap: _pickFont,
        ),
        ListTile(
          title: const Text('字号'),
          trailing: Text('${_s.fontSize}'),
          onTap: () => _pick<int>(
            title: '字幕字号',
            current: _s.fontSize,
            options: const [36, 42, 48, 55, 65, 75, 90],
            label: (o) => '$o',
            onPicked: (o) => _s.fontSize = o,
          ),
        ),
        ListTile(
          title: const Text('文字颜色'),
          trailing: _colorTrailing(_s.textColor, _kTextColors),
          onTap: () => _pick<int>(
            title: '文字颜色',
            current: _s.textColor,
            options: _kTextColors.values.toList(),
            label: (c) => _colorLabel(_kTextColors, c),
            leading: _swatch,
            onPicked: (c) => _s.textColor = c,
          ),
        ),
        ListTile(
          title: const Text('边框颜色'),
          trailing: _colorTrailing(_s.outlineColor, _kOutlineColors),
          onTap: () => _pick<int>(
            title: '边框颜色',
            current: _s.outlineColor,
            options: _kOutlineColors.values.toList(),
            label: (c) => _colorLabel(_kOutlineColors, c),
            leading: _swatch,
            onPicked: (c) => _s.outlineColor = c,
          ),
        ),
        ListTile(
          title: const Text('边框粗细'),
          trailing: Text(_num(_s.outlineSize)),
          onTap: () => _pick<double>(
            title: '边框粗细',
            current: _s.outlineSize,
            options: const [0.0, 1.0, 1.5, 2.0, 3.0, 4.0, 5.0],
            label: _num,
            onPicked: (v) => _s.outlineSize = v,
          ),
        ),
        ListTile(
          title: const Text('阴影大小'),
          trailing: Text(_num(_s.shadowOffset)),
          onTap: () => _pick<double>(
            title: '阴影大小',
            current: _s.shadowOffset,
            options: const [0.0, 1.0, 2.0, 3.0, 4.0],
            label: _num,
            onPicked: (v) => _s.shadowOffset = v,
          ),
        ),
        SwitchListTile(
          title: const Text('粗体'),
          value: _s.bold,
          onChanged: (v) => _update(() => _s.bold = v),
        ),
        SwitchListTile(
          title: const Text('覆盖 ASS 样式'),
          subtitle: const Text('用上面的字体、字号、颜色覆盖 ASS 字幕自带样式'),
          value: _s.assOverride,
          onChanged: (v) => _update(() => _s.assOverride = v),
        ),
        _SubtitlePreview(
          style: _s,
          fontFamily: _usingCustomFont && _customPreviewFamily != null
              ? _customPreviewFamily!
              : 'MiSans',
        ),
      ],
    );
  }

  Widget _libraryBody() {
    return ListView(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      children: [
        ListTile(
          title: const Text('缩略图生成策略'),
          subtitle: const Text('首帧 / 特定位置的帧 / 混合（智能：首帧大部分为纯色时改用指定位置）；改完回首页刷新缩略图'),
          trailing: Text(_kThumbStrategyLabels[_lib.thumbStrategy] ?? _lib.thumbStrategy),
          onTap: () => _pick<String>(
            title: '缩略图生成策略',
            current: _lib.thumbStrategy,
            options: const ['first', 'position', 'hybrid'],
            label: (o) => _kThumbStrategyLabels[o] ?? o,
            onPicked: (o) => _lib.thumbStrategy = o,
            library: true,
          ),
        ),
        ListTile(
          title: const Text('缩略图帧位置'),
          subtitle: const Text('取视频时长百分之多少处的画面（首帧策略下无效）'),
          enabled: _lib.thumbStrategy != 'first',
          trailing: Text('${(_lib.thumbPosition * 100).round()}%'),
          onTap: () => _pick<int>(
            title: '缩略图帧位置',
            current: (_lib.thumbPosition * 100).round(),
            options: _kThumbPositionOptions,
            label: (o) => '$o%',
            onPicked: (o) => _lib.thumbPosition = o / 100.0,
            library: true,
          ),
        ),
        SwitchListTile(
          title: const Text('显示隐藏视频（.nomedia 目录、隐藏文件）'),
          subtitle: const Text('系统默认隐藏带 .nomedia 的文件夹和以 . 开头的文件（如回收站里的 .trashed-…）；打开后需授予「所有文件访问权限」，直接遍历存储把这些视频也列出来'),
          value: _lib.showNoMedia,
          onChanged: (v) async {
            _updateLibrary(() => _lib.showNoMedia = v);
            if (!v) return;
            final messenger = ScaffoldMessenger.of(context);
            if (await MakuMpv.instance.hasAllFilesAccess()) return;
            await MakuMpv.instance.requestAllFilesAccess();
            messenger.showSnackBar(
              const SnackBar(content: Text('请在这里开启 Maku 的「所有文件访问」权限，返回首页后即可扫描隐藏视频')),
            );
          },
        ),
      ],
    );
  }

  Widget _historyBody() {
    return ListView(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      children: [
        SwitchListTile(
          title: const Text('播放进度'),
          subtitle: const Text('再次打开同一视频时恢复上次位置'),
          value: _h.restorePosition,
          onChanged: (v) => _update(() => _h.restorePosition = v),
        ),
        SwitchListTile(
          title: const Text('音量'),
          value: _h.restoreVolume,
          onChanged: (v) => _update(() => _h.restoreVolume = v),
        ),
        SwitchListTile(
          title: const Text('亮度'),
          value: _h.restoreBrightness,
          onChanged: (v) => _update(() => _h.restoreBrightness = v),
        ),
        SwitchListTile(
          title: const Text('倍速'),
          value: _h.restoreSpeed,
          onChanged: (v) => _update(() => _h.restoreSpeed = v),
        ),
        SwitchListTile(
          title: const Text('字幕轨'),
          value: _h.restoreSubtitleTrack,
          onChanged: (v) => _update(() => _h.restoreSubtitleTrack = v),
        ),
        SwitchListTile(
          title: const Text('音轨'),
          value: _h.restoreAudioTrack,
          onChanged: (v) => _update(() => _h.restoreAudioTrack = v),
        ),
      ],
    );
  }

  Widget _playerBody() {
    return ListView(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      children: [
        SwitchListTile(
          title: const Text('自动隐藏控件'),
          value: _p.autoHideControls,
          onChanged: (v) => _update(() => _p.autoHideControls = v),
        ),
        ListTile(
          title: const Text('隐藏时长'),
          enabled: _p.autoHideControls,
          trailing: Text('${_p.autoHideSeconds} 秒'),
          onTap: () => _pick<int>(
            title: '自动隐藏时长',
            current: _p.autoHideSeconds,
            options: const [2, 4, 6, 8, 10, 15],
            label: (o) => '$o 秒',
            onPicked: (o) => _p.autoHideSeconds = o,
          ),
        ),
        ListTile(
          title: const Text('解码方式'),
          subtitle: const Text('默认自动安全；重开视频生效'),
          trailing: Text(_kHwdecLabels[_p.hwdec] ?? _p.hwdec),
          onTap: () => _pick<String>(
            title: '解码方式',
            current: _p.hwdec,
            options: const ['auto-safe', 'mediacodec', 'mediacodec-copy', 'no'],
            label: (o) => _kHwdecLabels[o] ?? o,
            onPicked: (o) => _p.hwdec = o,
          ),
        ),
        ListTile(
          title: const Text('音频解码'),
          subtitle: const Text('选择音频解码方式；重开视频生效'),
          trailing: Text(_kAudioDecodeLabels[_p.audioDecode] ?? _p.audioDecode),
          onTap: () => _pick<String>(
            title: '音频解码',
            current: _p.audioDecode,
            options: const ['auto', 'ffmpeg', 'spdif'],
            label: (o) => _kAudioDecodeLabels[o] ?? o,
            onPicked: (o) => _p.audioDecode = o,
          ),
        ),
        SwitchListTile(
          title: const Text('快速定位'),
          subtitle: const Text('降低精确度：跳转时对齐到关键帧，速度更快（同 Reex）；滑动/双击计算出的目标进度不变'),
          value: _p.fastSeek,
          onChanged: (v) => _update(() => _p.fastSeek = v),
        ),
      ],
    );
  }

  Widget _gestureBody() {
    return ListView(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      children: [
        SwitchListTile(
          title: const Text('双击'),
          subtitle: const Text('播放 / 暂停'),
          value: _p.doubleTapEnabled,
          onChanged: (v) => _update(() => _p.doubleTapEnabled = v),
        ),
        SwitchListTile(
          title: const Text('双击'),
          subtitle: const Text('快进 / 快退'),
          value: _p.doubleTapSeekEnabled,
          onChanged: (v) => _update(() => _p.doubleTapSeekEnabled = v),
        ),
        ListTile(
          title: const Text('快进 / 快退时长'),
          enabled: _p.doubleTapSeekEnabled,
          trailing: Text('${_p.doubleTapSeekSeconds}s'),
          onTap: () => _pick<int>(
            title: '快进 / 快退时长',
            current: _p.doubleTapSeekSeconds,
            options: const [3, 5, 8, 10, 15, 30],
            label: (o) => '${o}s',
            onPicked: (o) => _p.doubleTapSeekSeconds = o,
          ),
        ),
        SwitchListTile(
          title: const Text('长按'),
          subtitle: const Text('倍速播放'),
          value: _p.longPressEnabled,
          onChanged: (v) => _update(() => _p.longPressEnabled = v),
        ),
        ListTile(
          title: const Text('长按倍速'),
          subtitle: const Text('长按时的播放速度'),
          enabled: _p.longPressEnabled,
          trailing: Text(_p.longPressSpeed.toStringAsFixed(2)),
          onTap: () => _pick<double>(
            title: '长按时的倍速',
            current: _p.longPressSpeed,
            options: const [1.5, 2.0, 2.5, 3.0],
            label: (s) => '${s}x',
            onPicked: (s) => _p.longPressSpeed = s,
          ),
        ),
        SwitchListTile(
          title: const Text('水平滑动'),
          subtitle: const Text('进度跳转'),
          value: _p.horizontalDragEnabled,
          onChanged: (v) => _update(() => _p.horizontalDragEnabled = v),
        ),
        SwitchListTile(
          title: const Text('左侧垂直滑动'),
          subtitle: const Text('调节播放窗口亮度，不影响系统亮度与自动亮度'),
          value: _p.verticalLeftEnabled,
          onChanged: (v) => _update(() => _p.verticalLeftEnabled = v),
        ),
        SwitchListTile(
          title: const Text('右侧垂直滑动'),
          subtitle: const Text('调节音量'),
          value: _p.verticalRightEnabled,
          onChanged: (v) => _update(() => _p.verticalRightEnabled = v),
        ),
      ],
    );
  }

  Widget _subtitleBody() {
    return ListView(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      children: [
        SwitchListTile(
          title: const Text('自动加载字幕'),
          subtitle: const Text('打开视频时自动加载同名字幕文件'),
          value: _p.subtitleAutoLoad,
          onChanged: (v) => _update(() => _p.subtitleAutoLoad = v),
        ),
        const _SectionHeader('字幕样式'),
        _subtitleStyleSection(),
      ],
    );
  }

  Widget _interpBody() {
    return ListView(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      children: [
        SwitchListTile(
          title: const Text('超分辨率（Anime4K）'),
          subtitle: const Text(
            '内置 Anime4K v4.0.1 轻量着色器链（适合动画）；与插帧 2× 互斥，开启时会自动关闭插帧并改用拷贝解码，GPU 负载较高；与播放页「更多」→「插帧与超分」同步',
          ),
          value: _p.superResolution,
          onChanged: (v) => _update(() {
            _p.superResolution = v;
            if (v) _p.interpEnabled = false;
          }),
        ),
        SwitchListTile(
          title: const Text('启用插帧 2×'),
          subtitle: const Text(
            '开启后播放视频默认使用 ZeroFG 插帧（帧率翻倍）；与播放页右上角「更多」→「插帧与超分」里的「插帧 2×」开关同步',
          ),
          value: _p.interpEnabled,
          onChanged: (v) => _update(() {
            _p.interpEnabled = v;
            if (v) _p.superResolution = false;
          }),
        ),
        SwitchListTile(
          title: const Text('全尺寸插帧画布'),
          subtitle: const Text(
            '默认关闭：半尺寸画布更省电、延迟更低、更稳；开启插帧后按完整分辨率计算，画面更清晰但更吃性能，部分片源可能跳帧（关闭插帧时不生效，仍走零拷贝）',
          ),
          value: _p.interpFullSize,
          onChanged: (v) => _update(() => _p.interpFullSize = v),
        ),
        SwitchListTile(
          title: const Text('显示帧率 / 延时角标'),
          subtitle: const Text(
            '默认关闭；播放页底栏右侧显示实时帧率 / 源帧率 / 延时，竖屏等窄屏下只显示实时帧率 / 延时（与播放页「更多」→「插帧与超分」里的同名开关同步）',
          ),
          value: _p.showStatsBadge,
          onChanged: (v) => _update(() => _p.showStatsBadge = v),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Text(
            '插帧 2× / 超分辨率也可以在播放页「更多」→「插帧与超分」里开关；两处状态同步并自动保存。\n\n'
            '超分辨率（Anime4K）与插帧 2× 互斥，开启其中一个会自动关闭另一个；进入画中画时两者都会自动关闭，退出后保持关闭。\n\n'
            '超分辨率使用内置 Anime4K v4.0.1 GLSL 着色器（MIT 许可），偏动漫向、GPU 负载较高；开启时本次播放临时使用 MediaCodec 拷贝模式（不覆盖你的解码方式设置）。\n\n'
            '插帧开启时，MKV 内嵌 ASS/SSA 字幕和手动导入的外挂字幕（ASS/SSA/SRT）由独立字幕层绘制、不参与插帧；其他字幕（内嵌图形字幕、网络流字幕等）仍由 mpv 烧录进画面，可能有轻微闪烁。\n\n'
            '帧生成：ZeroFG（https://github.com/ZeroFGLabs/ZeroFG）',
            style: TextStyle(height: 1.4),
          ),
        ),
      ],
    );
  }

  Widget _aboutBody() {
    return ListView(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      children: [
        const ListTile(
          title: Text('Maku'),
          subtitle: Text('版本 $_kAppVersion · 基于 Flutter + libmpv（mpv / FFmpeg / libplacebo）'),
        ),
        ListTile(
          title: const Text('字幕字体：MiSans'),
          subtitle: const Text('内置 MiSans 字体由小米科技有限责任公司（Xiaomi）提供，依据《MiSans 字体知识产权许可协议》免费使用'),
          onTap: _showMiSansLicense,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final Widget body = switch (widget.group) {
      _SettingsGroup.library => _libraryBody(),
      _SettingsGroup.history => _historyBody(),
      _SettingsGroup.screenshot => const SizedBox.shrink(),
      _SettingsGroup.player => _playerBody(),
      _SettingsGroup.gesture => _gestureBody(),
      _SettingsGroup.subtitle => _subtitleBody(),
      _SettingsGroup.interp => _interpBody(),
      _SettingsGroup.about => _aboutBody(),
    };
    return Scaffold(
      backgroundColor: MakuColors.pageBg(context),
      appBar: AppBar(
        title: Text(widget.group.title),
        backgroundColor: MakuColors.pageBg(context),
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: Material(
          color: MakuColors.card(context),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: MakuColors.outline(context)),
          ),
          clipBehavior: Clip.antiAlias,
          child: body,
        ),
      ),
    );
  }

  Future<void> _showMiSansLicense() {
    return showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('MiSans 字体知识产权许可协议'),
        content: const SingleChildScrollView(
          child: Text(
            '本应用内置 MiSans 字体（MiSans-Regular、MiSans-Bold）作为字幕字体。\n\n'
            'MiSans 字体由小米科技有限责任公司（Xiaomi）提供，版权归小米科技有限责任公司所有。\n'
            'Copyright © 2020-2025 Beijing Xiaomi Mobile Software Co.,Ltd. All Rights Reserved.\n\n'
            '根据《MiSans 字体知识产权许可协议》，小米授予您不可转让的、非独占的、免版税的、可撤销的、全球性的版权许可，可免费使用（含商业用途），但须遵守以下条件：\n'
            '1. 应在软件中特别注明使用了 MiSans 字体（见本页“关于”）；\n'
            '2. 不得对 MiSans 字体或其任何单独组件进行改编或二次开发；\n'
            '3. 不得单独将 MiSans 字体或其组件对外租赁、再许可、出借、分发或售卖；\n'
            '4. 应在字体的任何副本中保留版权声明和本协议。\n\n'
            '协议全文（PDF）：\n$_kLicensePdfUrl',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              _openUrl(_kLicensePdfUrl);
            },
            child: const Text('查看协议全文（PDF）'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }
}

/// Third-level page under 关于: compact privacy / permission / data summary.
class _PermissionsPage extends StatelessWidget {
  const _PermissionsPage();

  static const List<(IconData, String, String, String)> _permissions = [
    (
      Icons.smart_display_outlined,
      '读取视频',
      '扫描并列出本机存储中的视频文件',
      '按需',
    ),
    (
      Icons.folder_open_outlined,
      '所有文件访问',
      '仅在开启「显示隐藏视频」时用于扫描 .nomedia 与点文件',
      '可选',
    ),
    (
      Icons.picture_in_picture_alt_outlined,
      '画中画',
      '把视频缩到桌面小窗继续播放',
      '可选',
    ),
    (
      Icons.wifi_tethering_outlined,
      '本地网络',
      '访问同一局域网中的 SMB / WebDAV / FTP / IPTV 及局域网直链',
      '按需',
    ),
    (
      Icons.language_outlined,
      '网络访问',
      '仅播放网络直链或连接你配置的网络源时访问网络（INTERNET）',
      '按需',
    ),
  ];

  static const List<(String, String)> _components = [
    (
      'libmpv / mpv / FFmpeg / libplacebo',
      '播放内核，分别以 GPL-2.0-or-later、GPL-3.0-or-later、LGPL-2.1-or-later 许可发布',
    ),
    ('jcifs（codelibs/jcifs）', 'SMB 客户端，LGPL-2.1'),
    ('Anime4K v4.0.1', '超分辨率 GLSL 着色器，MIT 许可'),
    ('Flutter', '界面框架，BSD-3-Clause'),
    (
      'MiSans 字体',
      '内置字幕字体，由小米科技有限责任公司提供，依据《MiSans 字体知识产权许可协议》使用',
    ),
  ];

  Widget _chip(BuildContext context, String label) {
    final dark = MakuColors.isDark(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF1D3328) : const Color(0xFFE1F0E4),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: dark ? const Color(0xFF9ADFB0) : const Color(0xFF2E7D4F),
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          height: 1.1,
        ),
      ),
    );
  }

  Widget _permissionRow(
    BuildContext context,
    (IconData, String, String, String) entry,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          MakuIconBadge(entry.$1, size: 32),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.$2,
                  style: TextStyle(
                    color: MakuColors.text(context),
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    height: 1.25,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  entry.$3,
                  style: TextStyle(
                    color: MakuColors.muted(context),
                    fontSize: 11,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          _chip(context, entry.$4),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cardShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(18),
      side: BorderSide(color: MakuColors.outline(context)),
    );
    return Scaffold(
      backgroundColor: MakuColors.pageBg(context),
      appBar: AppBar(
        title: const Text('隐私与权限'),
        backgroundColor: MakuColors.pageBg(context),
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        children: [
          Material(
            color: MakuColors.card(context),
            shape: cardShape,
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      MakuIconBadge(Icons.verified_user_outlined, size: 28),
                      const SizedBox(width: 10),
                      Text(
                        '本地优先 · 开源透明',
                        style: TextStyle(
                          color: MakuColors.text(context),
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Maku 是一款开源、本地优先的 Android 视频播放器。所有播放记录、收藏、设置与网络源信息仅保存在本机，不会上传或自动同步。',
                    style: TextStyle(
                      color: MakuColors.textSecondary(context),
                      fontSize: 12.5,
                      height: 1.6,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
            child: Text(
              '权限用途',
              style: TextStyle(
                color: MakuColors.muted(context),
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.2,
              ),
            ),
          ),
          Material(
            color: MakuColors.card(context),
            shape: cardShape,
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (var i = 0; i < _permissions.length; i++) ...[
                  if (i > 0)
                    Container(
                      height: 1,
                      margin: const EdgeInsets.only(left: 58, right: 14),
                      color: MakuColors.outline(context),
                    ),
                  _permissionRow(context, _permissions[i]),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),
          Material(
            color: MakuColors.card(context),
            shape: cardShape,
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.info_outline,
                        size: 16,
                        color: MakuColors.accentStrong(context),
                      ),
                      const SizedBox(width: 7),
                      Text(
                        '数据与网络',
                        style: TextStyle(
                          color: MakuColors.text(context),
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 9),
                  Text(
                    '设置、播放历史、收藏与网络源保存在应用私有目录（shared_prefs/maku.xml），网络历史缩略图保存在私有文件目录（files/history_thumbs）；网络源凭据与网络历史中的地址使用 Android Keystore AES-GCM 加密，系统备份已关闭。只有播放或连接你配置的链接与网络源时才会访问网络；截图仅在你手动操作时保存到相册 Pictures/Maku。',
                    style: TextStyle(
                      color: MakuColors.textSecondary(context),
                      fontSize: 12,
                      height: 1.65,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              tilePadding: const EdgeInsets.symmetric(horizontal: 4),
              childrenPadding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
              title: Text(
                '开源组件与许可',
                style: TextStyle(
                  color: MakuColors.muted(context),
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              iconColor: MakuColors.muted(context),
              collapsedIconColor: MakuColors.muted(context),
              children: [
                for (final c in _components)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          c.$1,
                          style: TextStyle(
                            color: MakuColors.text(context),
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          c.$2,
                          style: TextStyle(
                            color: MakuColors.muted(context),
                            fontSize: 11,
                            height: 1.45,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
            child: Text(
              '更新日期：2026 年 12 月 24 日 · 拒绝权限或清除应用存储可删除本地数据，卸载不会删除相册中手动保存的截图。',
              style: TextStyle(
                color: MakuColors.muted(context),
                fontSize: 10.5,
                height: 1.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Rough on-screen preview of the subtitle style settings.
class _SubtitlePreview extends StatelessWidget {
  const _SubtitlePreview({required this.style, this.fontFamily = 'MiSans'});

  final SubtitleSettings style;
  final String fontFamily;

  @override
  Widget build(BuildContext context) {
    final base = TextStyle(
      fontFamily: fontFamily,
      fontSize: (style.fontSize * 0.5).clamp(16.0, 44.0),
      fontWeight: style.bold ? FontWeight.w700 : FontWeight.w400,
      color: Color(style.textColor),
      shadows: style.shadowOffset > 0
          ? [
              Shadow(
                color: Colors.black.withValues(alpha: 0.6),
                offset: Offset(style.shadowOffset, style.shadowOffset),
              ),
            ]
          : null,
    );
    final stroke = style.outlineSize > 0
        ? base.copyWith(
            color: null,
            foreground: Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = style.outlineSize * 0.5
              ..strokeJoin = StrokeJoin.round
              ..color = Color(style.outlineColor),
          )
        : null;
    const sample = '字幕样式预览 Subtitle 123';
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      height: 96,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Stack(
            alignment: Alignment.center,
            children: [
              if (stroke != null) Text(sample, style: stroke, maxLines: 1),
              Text(sample, style: base, maxLines: 1),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
      child: Text(
        title,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: Theme.of(context).colorScheme.primary,
            ),
      ),
    );
  }
}
