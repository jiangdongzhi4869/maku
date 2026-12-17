import 'package:material_ui/material_ui.dart';

import 'store.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final HistorySettings _s = MakuStore.instance.settings;

  void _update(VoidCallback change) {
    setState(change);
    MakuStore.instance.saveSettings();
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
            value: _s.restorePosition,
            onChanged: (v) => _update(() => _s.restorePosition = v),
          ),
          SwitchListTile(
            title: const Text('音量'),
            value: _s.restoreVolume,
            onChanged: (v) => _update(() => _s.restoreVolume = v),
          ),
          SwitchListTile(
            title: const Text('亮度'),
            value: _s.restoreBrightness,
            onChanged: (v) => _update(() => _s.restoreBrightness = v),
          ),
          SwitchListTile(
            title: const Text('倍速'),
            value: _s.restoreSpeed,
            onChanged: (v) => _update(() => _s.restoreSpeed = v),
          ),
          SwitchListTile(
            title: const Text('字幕轨'),
            value: _s.restoreSubtitleTrack,
            onChanged: (v) => _update(() => _s.restoreSubtitleTrack = v),
          ),
          SwitchListTile(
            title: const Text('音轨'),
            value: _s.restoreAudioTrack,
            onChanged: (v) => _update(() => _s.restoreAudioTrack = v),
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
