import 'package:material_ui/material_ui.dart';
import 'package:nt_helper/services/plugin_archive_presets.dart';

/// Prompts the user to pick which folder inside a plugin zip should be used as
/// the preset root when no standard `presets/` directory is present, or to skip
/// bundled preset installation.
class PresetFolderPickerDialog extends StatefulWidget {
  final String archiveName;
  final List<PresetFolderCandidate> candidates;

  const PresetFolderPickerDialog({
    super.key,
    required this.archiveName,
    required this.candidates,
  });

  static Future<PresetFolderCandidate?> show(
    BuildContext context, {
    required String archiveName,
    required List<PresetFolderCandidate> candidates,
  }) {
    if (candidates.isEmpty) {
      return Future.value(null);
    }
    return showDialog<PresetFolderCandidate?>(
      context: context,
      builder: (_) => PresetFolderPickerDialog(
        archiveName: archiveName,
        candidates: candidates,
      ),
    );
  }

  @override
  State<PresetFolderPickerDialog> createState() =>
      _PresetFolderPickerDialogState();
}

class _PresetFolderPickerDialogState extends State<PresetFolderPickerDialog> {
  late String _selectedFolderPath;

  @override
  void initState() {
    super.initState();
    _selectedFolderPath = widget.candidates.first.folderPath;
  }

  PresetFolderCandidate get _selectedCandidate => widget.candidates.firstWhere(
    (c) => c.folderPath == _selectedFolderPath,
    orElse: () => widget.candidates.first,
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Semantics(
        container: true,
        header: true,
        child: const Text('Install Bundled Presets'),
      ),
      content: SizedBox(
        width: 440,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '"${widget.archiveName}" contains JSON files outside a '
                'presets/ folder. Choose a preset root folder to install under '
                '/presets/, or skip preset installation.',
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: 6),
              Text(
                'Existing preset files on the SD card will not be overwritten.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              Flexible(
                child: RadioGroup<String>(
                  groupValue: _selectedFolderPath,
                  onChanged: (value) {
                    if (value != null) {
                      setState(() => _selectedFolderPath = value);
                    }
                  },
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final candidate in widget.candidates)
                          RadioListTile<String>(
                            value: candidate.folderPath,
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              candidate.folderPath,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              '${candidate.presetCount == 1 ? '1 preset' : '${candidate.presetCount} presets'} → ${candidate.targetPreview}',
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(null),
          child: const Text('Skip Presets'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_selectedCandidate),
          child: const Text('Install Presets'),
        ),
      ],
    );
  }
}
