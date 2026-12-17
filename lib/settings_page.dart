import 'package:material_ui/material_ui.dart';

import 'store.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final HistorySettings _h = MakuStore.instance.settings;
  final PlayerSettings _p = MakuStore.instance.player;

  void _update(VoidCallback change) {
    setState(change);
    MakuStore.instance.saveSettings();
  }

  Future<void> _pickInt({
    required String title,
    required int current,
    required List<int> options,
    required String Function(int) label,
    required void Function(int) onPicked,
  }) async {
    final picked = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(title),
        children: [
          for (final o in options)
            SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(o),
              child: Row(
                children: [
                  Icon(
                    o == current ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                    size: 20,
                  ),
                  const SizedBox(width: 12),
                  Text(label(o)),
                ],
              ),
            ),
        ],
      ),
    );
    if (picked != null) _update(() => onPicked(picked));
  }

  Future<void> _pickSpeed() async {
    const speeds = [1.5, 2.0, 2.5, 3.0];
    final picked = await showDialog<double>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('长按时的倍速'),
        children: [
          for (final s in speeds)
            SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(s),
              child: Row(
                children: [
                  Icon(
                    (s - _p.longPressSpeed).abs() < 0.001
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: 20,
                  ),
                  const SizedBox(width: 12),
                  Text('${s}x'),
                ],
              ),
            ),
        ],
      ),
    );
    if (picked != null) _update(() => _p.longPressSpeed = picked);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        children: [
          const _SectionHeader('播放历史记忆'),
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
          const Divider(),
          const _SectionHeader('播放器'),
          SwitchListTile(
            title: const Text('自动隐藏控件'),
            value: _p.autoHideControls,
            onChanged: (v) => _update(() => _p.autoHideControls = v),
          ),
          ListTile(
            title: const Text('隐藏时长'),
            enabled: _p.autoHideControls,
            trailing: Text('${_p.autoHideSeconds} 秒'),
            onTap: () => _pickInt(
              title: '自动隐藏时长',
              current: _p.autoHideSeconds,
              options: const [2, 4, 6, 8, 10, 15],
              label: (o) => '$o 秒',
              onPicked: (o) => _p.autoHideSeconds = o,
            ),
          ),
          const Divider(),
          const _SectionHeader('手势'),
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
            onTap: () => _pickInt(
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
            title: const Text('倍速'),
            subtitle: const Text('长按时的倍速'),
            enabled: _p.longPressEnabled,
            trailing: Text(_p.longPressSpeed.toStringAsFixed(2)),
            onTap: _pickSpeed,
          ),
          SwitchListTile(
            title: const Text('水平滑动'),
            subtitle: const Text('进度跳转'),
            value: _p.horizontalDragEnabled,
            onChanged: (v) => _update(() => _p.horizontalDragEnabled = v),
          ),
          SwitchListTile(
            title: const Text('左侧垂直滑动'),
            subtitle: const Text('调节亮度'),
            value: _p.verticalLeftEnabled,
            onChanged: (v) => _update(() => _p.verticalLeftEnabled = v),
          ),
          SwitchListTile(
            title: const Text('右侧垂直滑动'),
            subtitle: const Text('调节音量'),
            value: _p.verticalRightEnabled,
            onChanged: (v) => _update(() => _p.verticalRightEnabled = v),
          ),
          const Divider(),
          const _SectionHeader('字幕'),
          SwitchListTile(
            title: const Text('自动加载字幕'),
            subtitle: const Text('打开视频时自动加载同名字幕文件'),
            value: _p.subtitleAutoLoad,
            onChanged: (v) => _update(() => _p.subtitleAutoLoad = v),
          ),
          const Divider(),
          const _SectionHeader('关于'),
          const ListTile(
            title: Text('Maku'),
            subtitle: Text('基于 Flutter + libmpv（mpv / FFmpeg / libplacebo）'),
          ),
        ],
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
