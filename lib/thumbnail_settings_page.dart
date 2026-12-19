import 'package:material_ui/material_ui.dart';

import 'store.dart';

const Map<String, String> kThumbStrategyLabels = {
  'first': '首帧',
  'position': '特定位置的帧',
  'hybrid': '混合（智能）',
};

const Map<String, String> kThumbStrategyDescriptions = {
  'first': '使用视频的首帧',
  'position': '使用视频中特定位置的帧',
  'hybrid': '优先使用首帧。若其大部分为纯色，则改用视频中特定位置的帧。',
};

/// Summary shown in the main settings list.
String thumbStrategySummary(LibrarySettings lib) {
  final label = kThumbStrategyLabels[lib.thumbStrategy] ?? lib.thumbStrategy;
  if (lib.thumbStrategy == 'first') return label;
  return '$label · ${(lib.thumbPosition * 100).round()}%';
}

/// Thumbnail generation settings, modelled after NextPlayer's page:
/// strategy radio list + frame position slider.
class ThumbnailSettingsPage extends StatefulWidget {
  const ThumbnailSettingsPage({super.key});

  @override
  State<ThumbnailSettingsPage> createState() => _ThumbnailSettingsPageState();
}

class _ThumbnailSettingsPageState extends State<ThumbnailSettingsPage> {
  LibrarySettings get _lib => MakuStore.instance.library;

  void _setStrategy(String value) {
    setState(() => _lib.thumbStrategy = value);
    MakuStore.instance.saveLibrary();
  }

  void _setPosition(double percent) {
    setState(() => _lib.thumbPosition = (percent.round() / 100.0).clamp(0.0, 1.0));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final percent = (_lib.thumbPosition * 100).round();
    final sliderEnabled = _lib.thumbStrategy != 'first';
    return Scaffold(
      appBar: AppBar(title: const Text('缩略图生成')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
            child: Text(
              '缩略图生成策略',
              style: theme.textTheme.labelLarge?.copyWith(color: cs.primary),
            ),
          ),
          Card(
            margin: EdgeInsets.zero,
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (final entry in kThumbStrategyLabels.entries) ...[
                  ListTile(
                    leading: Icon(
                      _lib.thumbStrategy == entry.key
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      color: _lib.thumbStrategy == entry.key ? cs.primary : null,
                    ),
                    title: Text(entry.value),
                    subtitle: Text(kThumbStrategyDescriptions[entry.key] ?? ''),
                    onTap: () => _setStrategy(entry.key),
                  ),
                  if (entry.key != kThumbStrategyLabels.keys.last) const Divider(height: 1),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),
          Card(
            margin: EdgeInsets.zero,
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('帧位置', style: theme.textTheme.titleMedium),
                            const SizedBox(height: 2),
                            Text(
                              '视频时长的 $percent% 处的帧',
                              style: theme.textTheme.bodyMedium
                                  ?.copyWith(color: cs.onSurfaceVariant),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: '恢复默认（50%）',
                        icon: const Icon(Icons.restore),
                        onPressed: sliderEnabled
                            ? () {
                                _setPosition(50);
                                MakuStore.instance.saveLibrary();
                              }
                            : null,
                      ),
                    ],
                  ),
                  Slider(
                    value: percent.toDouble().clamp(0, 100),
                    min: 0,
                    max: 100,
                    divisions: 100,
                    label: '$percent%',
                    onChanged: sliderEnabled ? _setPosition : null,
                    onChangeEnd: sliderEnabled ? (_) => MakuStore.instance.saveLibrary() : null,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
