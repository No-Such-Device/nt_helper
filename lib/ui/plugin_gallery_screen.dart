import 'dart:async';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart';
import 'package:nt_helper/ui/gallery/gallery_recovery_panel.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:cross_file/cross_file.dart';
import 'package:file_picker/file_picker.dart';
import 'package:nt_helper/models/gallery_models.dart';
import 'package:nt_helper/services/gallery_service.dart';
import 'package:nt_helper/services/settings_service.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/db/daos/plugin_installations_dao.dart';
import 'package:nt_helper/ui/gallery/gallery_cubit.dart';
import 'package:nt_helper/ui/theme/app_theme.dart';
import 'package:nt_helper/ui/widgets/collection_expansion_panel.dart';
import 'package:nt_helper/ui/widgets/digit_shortcut_blocker.dart';
import 'package:nt_helper/ui/widgets/linkified_text.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:nt_helper/utils/responsive.dart';
import 'package:nt_helper/models/plugin_cleanup_outcome.dart';
import 'package:nt_helper/ui/widgets/plugin_cleanup_notice.dart';
import 'package:nt_helper/ui/widgets/preset_folder_picker_dialog.dart';

/// Selected local plugin file (name and raw bytes) for testing/DI of file picker.
typedef LocalPluginFileSelection = ({String name, Uint8List bytes});

/// Callback to pick a local plugin file (`.o`, `.lua`, `.3pot`, or `.zip`).
typedef LocalPluginFilePicker = Future<LocalPluginFileSelection?> Function();

bool _isDevicePluginAlgorithm(AlgorithmInfo algorithm) {
  if (algorithm.isPlugin) return true;
  if (algorithm.filename != null && algorithm.filename!.isNotEmpty) return true;
  return algorithm.guid != algorithm.guid.toLowerCase();
}

Set<String>? _getDevicePluginGuidsFromState(DistingState state) {
  if (state is! DistingStateSynchronized || state.offline || state.demo) {
    return null;
  }
  if (state.algorithms.isEmpty) return null;

  return state.algorithms
      .where(_isDevicePluginAlgorithm)
      .map((algorithm) => algorithm.guid)
      .where((guid) => guid.isNotEmpty)
      .toSet();
}

Map<String, String>? _getDevicePluginPathsFromState(DistingState state) {
  if (state is! DistingStateSynchronized || state.offline || state.demo) {
    return null;
  }
  if (state.algorithms.isEmpty) return null;

  final paths = <String, String>{};
  for (final algorithm in state.algorithms) {
    if (!_isDevicePluginAlgorithm(algorithm)) continue;
    final guid = algorithm.guid;
    final filename = algorithm.filename;
    if (guid.isNotEmpty && filename != null && filename.isNotEmpty) {
      paths[guid] = filename;
    }
  }
  return paths;
}

/// Unified Plugin Manager screen — single page with no tabs
class PluginGalleryScreen extends StatelessWidget {
  final DistingCubit distingCubit;
  final AppDatabase database;
  final GalleryService? galleryService;
  final LocalPluginFilePicker? pickLocalPluginFile;

  const PluginGalleryScreen({
    super.key,
    required this.distingCubit,
    required this.database,
    this.galleryService,
    this.pickLocalPluginFile,
  });

  @override
  Widget build(BuildContext context) {
    final galleryService =
        this.galleryService ??
        GalleryService(settingsService: SettingsService(), database: database);

    return MultiBlocProvider(
      providers: [
        BlocProvider.value(value: distingCubit),
        BlocProvider(
          create: (context) {
            final devicePluginGuids = _getDevicePluginGuidsFromState(
              distingCubit.state,
            );
            final devicePluginPaths = _getDevicePluginPathsFromState(
              distingCubit.state,
            );
            return GalleryCubit(galleryService)..loadGallery(
              devicePluginGuids: devicePluginGuids,
              devicePluginPaths: devicePluginPaths,
            );
          },
        ),
      ],
      child: _PluginGalleryView(
        distingCubit: distingCubit,
        database: database,
        galleryService: galleryService,
        pickLocalPluginFile: pickLocalPluginFile,
      ),
    );
  }
}

class _PluginGalleryView extends StatefulWidget {
  final DistingCubit distingCubit;
  final AppDatabase database;
  final GalleryService galleryService;
  final LocalPluginFilePicker? pickLocalPluginFile;

  const _PluginGalleryView({
    required this.distingCubit,
    required this.database,
    required this.galleryService,
    this.pickLocalPluginFile,
  });

  @override
  State<_PluginGalleryView> createState() => _PluginGalleryViewState();
}

enum _PluginSection {
  updates('Updates Available'),
  installed('Installed'),
  available('Available');

  const _PluginSection(this.title);
  final String title;
}

extension on GalleryLoaded {
  String get installSummary {
    if (installStatuses.isEmpty) return '';
    final remaining = pendingInstalls;
    if (remaining > 0) return 'Installing… $remaining remaining';
    final presetSummary = formatPresetCountsSummary(
      installed: batchPresetsInstalled,
      skipped: batchPresetsSkipped,
      failed: batchPresetsFailed,
    );
    if (installFailures > 0) {
      final base = installBatchSize == 1
          ? 'Installation failed'
          : '$installFailures of $installBatchSize failed';
      return presetSummary == null ? base : '$base · $presetSummary';
    }
    return presetSummary == null
        ? 'Installation complete'
        : 'Installation complete · $presetSummary';
  }
}

class _PluginGalleryViewState extends State<_PluginGalleryView> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final _collapsedSections = <_PluginSection>{};

  // Drag and drop / local install state
  bool _isDragOver = false;
  bool _isInstallingFile = false;
  String? _installingFileName;
  String? _localInstallSummary;
  Timer? _localInstallSummaryTimer;

  @override
  void initState() {
    super.initState();
    _searchController.addListener(() {
      context.read<GalleryCubit>().applyFilters(
        searchQuery: _searchController.text,
      );
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _searchFocusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _localInstallSummaryTimer?.cancel();
    _searchController.dispose();
    _searchFocusNode.dispose();
    widget.galleryService.dispose();
    super.dispose();
  }

  Set<String>? _getDevicePluginGuids() {
    return _getDevicePluginGuidsFromState(widget.distingCubit.state);
  }

  Map<String, String>? _getDevicePluginPaths() {
    return _getDevicePluginPathsFromState(widget.distingCubit.state);
  }

  @override
  Widget build(BuildContext context) {
    return BlocConsumer<GalleryCubit, GalleryState>(
      listenWhen: (previous, current) =>
          previous is GalleryUnavailable ||
          current is GalleryUnavailable ||
          (previous is! GalleryLoaded && current is GalleryLoaded),
      listener: (context, state) {
        final message = state is GalleryUnavailable
            ? state.retrying
                  ? 'Retrying gallery transfer'
                  : state.message
            : state is GalleryLoaded
            ? 'Gallery available'
            : null;
        if (message != null) {
          SemanticsService.sendAnnouncement(
            View.of(context),
            message,
            TextDirection.ltr,
          );
        }
      },
      builder: (context, state) {
        final isDesktop =
            !kIsWeb &&
            (defaultTargetPlatform == TargetPlatform.windows ||
                defaultTargetPlatform == TargetPlatform.macOS ||
                defaultTargetPlatform == TargetPlatform.linux);

        final content = Stack(
          children: [
            Scaffold(appBar: _buildAppBar(state), body: _buildBody(state)),
            if (isDesktop && _isDragOver) _buildDragOverlay(),
            if (_isInstallingFile) _buildInstallOverlay(),
          ],
        );

        // Add drag and drop on desktop
        if (isDesktop) {
          return DropTarget(
            onDragDone: _handleDragDone,
            onDragEntered: _handleDragEntered,
            onDragExited: _handleDragExited,
            child: content,
          );
        }

        return content;
      },
    );
  }

  PreferredSizeWidget _buildAppBar(GalleryState state) {
    final isRefreshing =
        state is GalleryLoading ||
        (state is GalleryUnavailable && state.retrying) ||
        (state is GalleryLoaded && state.isRefreshing);

    return AppBar(
      title: const Text('Plugin Manager'),
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
      actions: [
        // Backup
        if (!kIsWeb &&
            (Platform.isWindows || Platform.isMacOS || Platform.isLinux))
          IconButton(
            onPressed: _backupPlugins,
            icon: const Icon(Icons.backup, semanticLabel: 'Backup Plugins'),
            tooltip: 'Backup Plugins',
          ),
        // Install from file
        IconButton(
          onPressed: _installFromFile,
          icon: const Icon(
            Icons.upload_file,
            semanticLabel: 'Install from File',
          ),
          tooltip: 'Install from File',
        ),
        // Reboot
        IconButton(
          onPressed: _confirmReboot,
          icon: const Icon(Icons.restart_alt, semanticLabel: 'Reboot Device'),
          tooltip: 'Reboot Device',
        ),
        // Settings
        IconButton(
          icon: const Icon(Icons.settings, semanticLabel: 'Settings'),
          onPressed: () {
            IDistingMidiManager? midiManager;
            List<AlgorithmInfo>? algorithms;
            final state = widget.distingCubit.state;
            if (state is DistingStateSynchronized && !state.offline) {
              midiManager = widget.distingCubit.requireDisting();
              algorithms = state.algorithms;
            }
            context.showSettingsDialog(
              midiManager: midiManager,
              algorithms: algorithms,
              ccNotificationDiagnostics:
                  widget.distingCubit.ccNotificationDiagnostics,
            );
          },
          tooltip: 'Settings',
        ),
        // Refresh
        IconButton(
          icon: isRefreshing
              ? SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                )
              : const Icon(Icons.sync, semanticLabel: 'Refresh Gallery'),
          onPressed: isRefreshing
              ? null
              : () => context.read<GalleryCubit>().refreshUpdates(
                  devicePluginGuids: _getDevicePluginGuids(),
                  devicePluginPaths: _getDevicePluginPaths(),
                ),
          tooltip: 'Refresh Gallery',
        ),
      ],
    );
  }

  Widget _buildBody(GalleryState state) {
    if (state is GalleryUnavailable) {
      return GalleryRecoveryPanel(
        message: state.message,
        retrying: state.retrying,
        onRetry: () => context.read<GalleryCubit>().loadGallery(
          devicePluginGuids: _getDevicePluginGuids(),
          devicePluginPaths: _getDevicePluginPaths(),
        ),
      );
    }
    if (state is GalleryInitial || state is GalleryLoading) {
      return const Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 16),
            Text('Loading gallery...'),
          ],
        ),
      );
    }

    if (state is GalleryError) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.error_outline,
              size: 64,
              color: Theme.of(context).colorScheme.error,
            ),
            const SizedBox(height: 16),
            Text(
              'Failed to load gallery',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 8),
            Text(
              state.message,
              style: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(color: Theme.of(context).colorScheme.error),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: () => context.read<GalleryCubit>().loadGallery(
                forceRefresh: true,
                devicePluginGuids: _getDevicePluginGuids(),
                devicePluginPaths: _getDevicePluginPaths(),
              ),
              child: const Text('Retry'),
            ),
          ],
        ),
      );
    }

    if (state is! GalleryLoaded) return const SizedBox.shrink();

    return FocusTraversalGroup(
      policy: OrderedTraversalPolicy(),
      child: Column(
        children: [
          FocusTraversalOrder(
            order: const NumericFocusOrder(0),
            child: _buildSearchAndFilters(state),
          ),
          Expanded(
            child: FocusTraversalOrder(
              order: const NumericFocusOrder(1),
              child: _buildPluginView(state),
            ),
          ),
        ],
      ),
    );
  }

  // --- Search & Filters ---

  Widget _buildSearchAndFilters(GalleryLoaded state) {
    final isMobile = Responsive.isMobile(context);
    final padding = Responsive.getScreenPadding(context);
    final filterSpacing = Responsive.getFilterSpacing(context);

    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(
          bottom: BorderSide(
            color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.2),
          ),
        ),
      ),
      child: Column(
        children: [
          if (isMobile) ...[
            DigitShortcutBlocker(
              child: TextField(
                controller: _searchController,
                focusNode: _searchFocusNode,
                decoration: InputDecoration(
                  hintText: 'Search plugins...',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _searchController.text.isNotEmpty
                      ? IconButton(
                          icon: const Icon(
                            Icons.clear,
                            semanticLabel: 'Clear search',
                          ),
                          onPressed: () {
                            _searchController.clear();
                            context.read<GalleryCubit>().clearFilters();
                          },
                        )
                      : null,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                ),
              ),
            ),
            SizedBox(height: filterSpacing),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _buildCategoryFilter(state),
                  SizedBox(width: filterSpacing),
                  _buildTypeFilter(state),
                  SizedBox(width: filterSpacing),
                  _buildFeaturedFilter(state),
                  if (state.selectedCategory != null ||
                      state.selectedType != null ||
                      state.showFeaturedOnly ||
                      _searchController.text.isNotEmpty) ...[
                    SizedBox(width: filterSpacing),
                    _buildClearFilter(),
                  ],
                ],
              ),
            ),
          ] else ...[
            Row(
              children: [
                Expanded(
                  child: DigitShortcutBlocker(
                    child: TextField(
                      controller: _searchController,
                      focusNode: _searchFocusNode,
                      decoration: InputDecoration(
                        hintText: 'Search plugins...',
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: _searchController.text.isNotEmpty
                            ? IconButton(
                                icon: const Icon(
                                  Icons.clear,
                                  semanticLabel: 'Clear search',
                                ),
                                onPressed: () {
                                  _searchController.clear();
                                  context.read<GalleryCubit>().clearFilters();
                                },
                              )
                            : null,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                _buildCategoryFilter(state),
                const SizedBox(width: 8),
                _buildTypeFilter(state),
                const SizedBox(width: 8),
                _buildFeaturedFilter(state),
                const SizedBox(width: 8),
                if (state.selectedCategory != null ||
                    state.selectedType != null ||
                    state.showFeaturedOnly ||
                    _searchController.text.isNotEmpty)
                  _buildClearFilter(),
              ],
            ),
          ],
          SizedBox(height: isMobile ? filterSpacing : 12),
          Row(
            children: [
              Text(
                '${state.filteredPlugins.length} plugin${state.filteredPlugins.length == 1 ? '' : 's'}',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurface
                      .withValues(alpha: 0.6),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Builder(
                  builder: (context) {
                    final summaryText = state.installSummary.isNotEmpty
                        ? state.installSummary
                        : (_localInstallSummary ?? '');
                    final textWidget = Text(
                      summaryText,
                      style: Theme.of(context).textTheme.bodySmall,
                      textAlign: TextAlign.end,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    );
                    return Semantics(
                      container: true,
                      liveRegion: true,
                      child: summaryText.isEmpty
                          ? textWidget
                          : Tooltip(message: summaryText, child: textWidget),
                    );
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCategoryFilter(GalleryLoaded state) {
    if (state.gallery.categories.isEmpty) return const SizedBox.shrink();

    return PopupMenuButton<String?>(
      child: Semantics(
        label: 'Category filter: ${state.selectedCategory ?? "All"}',
        hint: 'Double-tap to change category',
        button: true,
        excludeSemantics: true,
        child: Chip(
          avatar: Icon(
            Icons.category,
            size: 18,
            color: Theme.of(context).colorScheme.onSurface
                .withValues(alpha: 0.7),
          ),
          label: Text(state.selectedCategory ?? 'Category'),
          deleteIcon: Icon(
            Icons.arrow_drop_down,
            size: 18,
            color: Theme.of(context).colorScheme.onSurface
                .withValues(alpha: 0.7),
          ),
          onDeleted: () {},
        ),
      ),
      onSelected: (value) {
        context.read<GalleryCubit>().applyFilters(category: value);
      },
      itemBuilder: (context) => [
        const PopupMenuItem<String?>(
          value: null,
          child: Text('All Categories'),
        ),
        ...(state.gallery.categories).map(
          (cat) => PopupMenuItem<String>(
            value: cat.id,
            child: Row(
              children: [
                if (cat.icon != null) ...[
                  ExcludeSemantics(
                    child: Icon(_getIconData(cat.icon!), size: 16),
                  ),
                  const SizedBox(width: 8),
                ],
                Text(cat.name),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTypeFilter(GalleryLoaded state) {
    return PopupMenuButton<GalleryPluginType?>(
      child: Semantics(
        label: 'Type filter: ${state.selectedType?.displayName ?? "All"}',
        hint: 'Double-tap to change type',
        button: true,
        excludeSemantics: true,
        child: Chip(
          avatar: Icon(
            Icons.extension,
            size: 18,
            color: Theme.of(context).colorScheme.onSurface
                .withValues(alpha: 0.7),
          ),
          label: Text(state.selectedType?.displayName ?? 'Type'),
          deleteIcon: Icon(
            Icons.arrow_drop_down,
            size: 18,
            color: Theme.of(context).colorScheme.onSurface
                .withValues(alpha: 0.7),
          ),
          onDeleted: () {},
        ),
      ),
      onSelected: (value) {
        context.read<GalleryCubit>().applyFilters(type: value);
      },
      itemBuilder: (context) => [
        const PopupMenuItem<GalleryPluginType?>(
          value: null,
          child: Text('All Types'),
        ),
        ...GalleryPluginType.values.map(
          (type) => PopupMenuItem<GalleryPluginType>(
            value: type,
            child: Text(type.displayName),
          ),
        ),
      ],
    );
  }

  Widget _buildFeaturedFilter(GalleryLoaded state) {
    return FilterChip(
      avatar: Icon(
        Icons.star,
        size: 18,
        color: state.showFeaturedOnly
            ? Theme.of(context).colorScheme.onPrimary
            : Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7),
      ),
      label: const Text('Featured'),
      selected: state.showFeaturedOnly,
      selectedColor: Theme.of(context).colorScheme.primary,
      showCheckmark: false,
      labelStyle: TextStyle(
        color: state.showFeaturedOnly
            ? Theme.of(context).colorScheme.onPrimary
            : null,
      ),
      onSelected: (selected) {
        context.read<GalleryCubit>().applyFilters(featured: selected);
      },
    );
  }

  Widget _buildClearFilter() {
    return ActionChip(
      avatar: Icon(
        Icons.clear,
        size: 18,
        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7),
      ),
      label: const Text('Clear'),
      onPressed: () {
        _searchController.clear();
        context.read<GalleryCubit>().clearFilters();
      },
    );
  }

  // --- Plugin Views ---

  Widget _buildPluginView(GalleryLoaded state) {
    final filteredPlugins = state.filteredPlugins;
    if (filteredPlugins.isEmpty) return _buildEmptyPluginState();

    final sections = filteredPlugins.groupListsBy(
      (plugin) => switch (state.updateInfo[plugin.id]?.hasUpdate) {
        true => _PluginSection.updates,
        false => _PluginSection.installed,
        null => _PluginSection.available,
      },
    );

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        for (final section in _PluginSection.values)
          if (sections[section] case final plugins?) ...[
            _buildSectionHeader(section, plugins, state),
            if (!_collapsedSections.contains(section)) ...[
              const SizedBox(height: 8),
              for (final plugin in plugins) _buildPluginListTile(plugin, state),
              const SizedBox(height: 12),
            ],
          ],
      ],
    );
  }

  Widget _buildEmptyPluginState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.search_off,
            size: 64,
            color: Theme.of(context).colorScheme.onSurface
                .withValues(alpha: 0.4),
          ),
          const SizedBox(height: 16),
          Text(
            'No plugins found',
            style: Theme.of(context).textTheme.headlineSmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurface
                  .withValues(alpha: 0.6),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Try adjusting your search or filters',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurface
                  .withValues(alpha: 0.4),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(
    _PluginSection section,
    List<GalleryPlugin> plugins,
    GalleryLoaded state,
  ) {
    final expanded = !_collapsedSections.contains(section);
    final showUpdateAll =
        section == _PluginSection.updates && plugins.length > 1;
    final compact = Responsive.isMobile(context);
    final textTheme = Theme.of(context).textTheme;
    final titleStyle = compact ? textTheme.titleMedium : textTheme.titleLarge;

    void toggle() => setState(() {
      if (expanded) {
        _collapsedSections.add(section);
      } else {
        _collapsedSections.remove(section);
      }
    });

    return Row(
      key: ValueKey(section),
      children: [
        Expanded(
          child: Semantics(
            container: true,
            header: true,
            button: true,
            expanded: expanded,
            onCollapse: expanded ? toggle : null,
            onExpand: expanded ? null : toggle,
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: toggle,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  minHeight: kMinInteractiveDimension,
                ),
                child: Row(
                  children: [
                    Icon(expanded ? Icons.expand_more : Icons.chevron_right),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${section.title} (${plugins.length})',
                        style: titleStyle?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (showUpdateAll) ...[
          const SizedBox(width: 8),
          FilledButton.tonalIcon(
            onPressed: state.pendingInstalls > 0
                ? null
                : () => plugins.forEach(_doInstallPlugin),
            icon: compact ? null : const Icon(Icons.system_update, size: 18),
            label: const Text('Update All'),
            style: FilledButton.styleFrom(
              backgroundColor: context.appColors.warning.color,
              foregroundColor: context.appColors.warning.onColor,
            ),
          ),
        ],
      ],
    );
  }

  // --- Plugin List Tile ---

  Widget _buildPluginListTile(GalleryPlugin plugin, GalleryLoaded state) {
    final author = plugin.getAuthor(state.gallery);
    final category = plugin.getCategory(state.gallery);
    final updateInfo = state.updateInfo[plugin.id];
    final hasUpdate = updateInfo?.hasUpdate ?? false;
    final isInstalled = updateInfo != null;
    final installStatus = state.installStatuses[plugin.id];
    final galleryCubit = context.read<GalleryCubit>();

    return Semantics(
      label:
          '${plugin.name}, ${plugin.type.displayName}${hasUpdate
              ? ', update available'
              : isInstalled
              ? ', installed'
              : ''}',
      container: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 72),
        child: Card(
          margin: const EdgeInsets.only(bottom: 8),
          child: Column(
            children: [
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                leading: (plugin.featured || plugin.isCollection)
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (plugin.featured)
                            Icon(
                              Icons.star,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          if (plugin.isCollection)
                            Padding(
                              padding: EdgeInsets.only(
                                left: plugin.featured ? 4 : 0,
                              ),
                              child: Icon(
                                Icons.folder_copy,
                                color: Theme.of(context).colorScheme.tertiary,
                              ),
                            ),
                        ],
                      )
                    : null,
                title: Text(
                  plugin.name,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (author != null)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.person,
                                size: 12,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                              const SizedBox(width: 4),
                              Flexible(
                                child: Text(
                                  author.name,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ),
                            ],
                          ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.secondary,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            plugin.type.displayName,
                            style: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSecondary,
                                ),
                          ),
                        ),
                        if (category != null)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.outline
                                  .withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              category.name,
                              style: Theme.of(context).textTheme.labelSmall,
                            ),
                          ),
                        if (updateInfo != null) _buildVersionBadge(updateInfo),
                      ],
                    ),
                    const SizedBox(height: 4),
                    LinkifiedText(
                      text: plugin.description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                trailing: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: 160,
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 300),
                        switchInCurve: Curves.easeOut,
                        switchOutCurve: Curves.easeIn,
                        child: installStatus != null
                            ? Center(
                                child: _buildInstallProgress(
                                  plugin.id,
                                  installStatus,
                                ),
                              )
                            : Row(
                                key: const ValueKey('trailing_actions'),
                                mainAxisAlignment: MainAxisAlignment.end,
                                children: [
                                  if (plugin.formattedLatestVersion.isNotEmpty)
                                    Flexible(
                                      child: Padding(
                                        padding: const EdgeInsets.only(
                                          right: 8,
                                        ),
                                        child: Text(
                                          plugin.formattedLatestVersion,
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodySmall,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ),
                                  if (plugin.hasReadmeDocumentation)
                                    IconButton(
                                      icon: Icon(
                                        Icons.description_outlined,
                                        semanticLabel: 'View Documentation',
                                        size: 20,
                                        color: Theme.of(context)
                                            .colorScheme
                                            .onSurface
                                            .withValues(alpha: 0.6),
                                      ),
                                      tooltip: 'View Documentation',
                                      onPressed: () =>
                                          _showReadmeDialog(plugin),
                                    ),
                                  const SizedBox(width: 4),
                                  _buildListActionButton(
                                    plugin,
                                    hasUpdate,
                                    isInstalled,
                                    galleryCubit,
                                  ),
                                ],
                              ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildListActionButton(
    GalleryPlugin plugin,
    bool hasUpdate,
    bool isInstalled,
    GalleryCubit galleryCubit,
  ) {
    if (plugin.isCollection) {
      return IconButton(
        icon: const Icon(Icons.folder_open, semanticLabel: 'Show contents'),
        onPressed: () => _showCollectionDialog(plugin, galleryCubit),
        tooltip: 'Show contents',
        color: Theme.of(context).colorScheme.primary,
      );
    }

    if (hasUpdate) {
      return IconButton(
        icon: const Icon(Icons.update, semanticLabel: 'Update'),
        onPressed: () => _doInstallPlugin(plugin),
        tooltip: 'Update',
        color: context.appColors.warning.color,
      );
    }

    if (isInstalled) {
      return IconButton(
        icon: const Icon(Icons.refresh, semanticLabel: 'Reinstall'),
        onPressed: () => _doInstallPlugin(plugin),
        tooltip: 'Reinstall',
        color: Theme.of(context).colorScheme.primary,
      );
    }

    return IconButton(
      icon: const Icon(Icons.download, semanticLabel: 'Install'),
      onPressed: () => _doInstallPlugin(plugin),
      tooltip: 'Install',
      color: Theme.of(context).colorScheme.primary,
    );
  }

  // --- Install Progress ---

  Widget _buildInstallProgress(String pluginId, PluginInstallStatus status) {
    if (status.phase == PluginInstallPhase.completed ||
        status.phase == PluginInstallPhase.failed) {
      return _InstallResult(
        key: ValueKey((pluginId, status.phase)),
        status: status,
      );
    }

    if (status.phase == PluginInstallPhase.queued) {
      return Row(
        key: ValueKey('queued_$pluginId'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.schedule,
            size: 16,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 8),
          Text(
            'Queued',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      );
    }

    // Active install
    final phaseText = switch (status.phase) {
      PluginInstallPhase.downloading => 'Downloading...',
      PluginInstallPhase.extracting => 'Extracting...',
      PluginInstallPhase.installing => 'Installing...',
      _ => '',
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                value: status.progress > 0 ? status.progress : null,
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                phaseText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (status.progress > 0) ...[
              const SizedBox(width: 8),
              Text('${(status.progress * 100).toInt()}%'),
            ],
          ],
        ),
        const SizedBox(height: 4),
        LinearProgressIndicator(
          value: status.progress > 0 ? status.progress : null,
        ),
      ],
    );
  }

  Widget _buildVersionBadge(PluginUpdateInfo info) {
    final isUntracked =
        info.installedVersion == 'unknown' ||
        info.installedVersion == 'user-installed' ||
        info.installedVersion == 'device-detected';

    final label = isUntracked
        ? 'Installed (untracked)'
        : 'Installed ${GalleryService.extractSemver(info.installedVersion)}';

    final color = info.hasUpdate
        ? context.appColors.warning.color
        : Theme.of(context).colorScheme.secondary;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(color: color),
      ),
    );
  }

  // --- Install Actions ---

  Future<PresetFolderCandidate?> _pickPresetFolder(
    String archiveName,
    List<PresetFolderCandidate> candidates,
  ) async {
    if (!mounted) return null;
    final wasOverlayVisible = _isInstallingFile;
    if (wasOverlayVisible) {
      setState(() => _isInstallingFile = false);
    }
    try {
      return await PresetFolderPickerDialog.show(
        context,
        archiveName: archiveName,
        candidates: candidates,
      );
    } finally {
      if (wasOverlayVisible && mounted) {
        setState(() => _isInstallingFile = true);
      }
    }
  }

  void _showPresetFailureSnackBar(PresetInstallationResult result) {
    if (!mounted || !result.hasFailures) return;
    final noun = result.failedCount == 1 ? 'preset' : 'presets';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Failed to install ${result.failedCount} $noun. '
          'Existing presets were left untouched.',
        ),
        backgroundColor: Theme.of(context).colorScheme.error,
      ),
    );
  }

  void _setLocalInstallSummary(
    String message, {
    Duration duration = const Duration(seconds: 5),
  }) {
    if (!mounted) return;
    _localInstallSummaryTimer?.cancel();
    setState(() => _localInstallSummary = message);
    SemanticsService.sendAnnouncement(
      View.of(context),
      message,
      TextDirection.ltr,
    );
    _localInstallSummaryTimer = Timer(duration, () {
      if (mounted) {
        setState(() => _localInstallSummary = null);
      }
    });
  }

  void _doInstallPlugin(GalleryPlugin plugin) {
    final galleryCubit = context.read<GalleryCubit>();
    final distingCubit = context.read<DistingCubit>();

    galleryCubit.installPlugin(
      plugin,
      distingInstallPlugin:
          (
            fileName,
            fileData, {
            onProgress,
            galleryPluginId,
            galleryPluginVersion,
          }) => distingCubit.installPlugin(
            fileName,
            fileData,
            onProgress: onProgress,
            galleryPluginId: galleryPluginId,
            galleryPluginVersion: galleryPluginVersion,
          ),
      distingInstallSample: (targetPath, fileData, {onProgress}) async {
        return await distingCubit.installSampleFile(
          targetPath,
          fileData,
          onProgress: onProgress,
        );
      },
      distingInstallPreset: (targetPath, fileData, {onProgress}) async {
        return await distingCubit.installPresetFile(
          targetPath,
          fileData,
          onProgress: onProgress,
        );
      },
      selectPresetFolder: _pickPresetFolder,
      onComplete: () {
        if (mounted) {
          galleryCubit.refreshUpdates(
            devicePluginGuids: _getDevicePluginGuids(),
            devicePluginPaths: _getDevicePluginPaths(),
          );
        }
      },
      onCleanupOutcome: _showCleanupOutcome,
      onPresetInstallComplete: _showPresetFailureSnackBar,
      onError: (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Installation failed: $error'),
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
          );
        }
      },
    );
  }

  void _doInstallCollectionPlugins(
    String pluginId,
    List<CollectionPlugin> selected,
  ) {
    final galleryCubit = context.read<GalleryCubit>();
    final distingCubit = context.read<DistingCubit>();

    galleryCubit.installCollectionPlugins(
      pluginId,
      selected,
      distingInstallPlugin:
          (
            fileName,
            fileData, {
            onProgress,
            galleryPluginId,
            galleryPluginVersion,
          }) => distingCubit.installPlugin(
            fileName,
            fileData,
            onProgress: onProgress,
            galleryPluginId: galleryPluginId,
            galleryPluginVersion: galleryPluginVersion,
          ),
      distingInstallSample: (targetPath, fileData, {onProgress}) async {
        return await distingCubit.installSampleFile(
          targetPath,
          fileData,
          onProgress: onProgress,
        );
      },
      distingInstallPreset: (targetPath, fileData, {onProgress}) async {
        return await distingCubit.installPresetFile(
          targetPath,
          fileData,
          onProgress: onProgress,
        );
      },
      selectPresetFolder: _pickPresetFolder,
      onComplete: () {
        if (mounted) {
          galleryCubit.refreshUpdates(
            devicePluginGuids: _getDevicePluginGuids(),
            devicePluginPaths: _getDevicePluginPaths(),
          );
        }
      },
      onCleanupOutcome: _showCleanupOutcome,
      onPresetInstallComplete: _showPresetFailureSnackBar,
      onError: (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Installation failed: $error'),
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
          );
        }
      },
    );
  }

  void _showCleanupOutcome(PluginCleanupOutcome outcome) {
    if (!mounted) return;
    showPluginCleanupNotice(
      ScaffoldMessenger.of(context),
      outcome,
      Theme.of(context).colorScheme,
    );
  }

  // --- AppBar Actions ---

  Future<void> _installFromFile() async {
    final scaffoldMessenger = ScaffoldMessenger.of(context);
    final theme = Theme.of(context);

    try {
      final isDesktop =
          !kIsWeb &&
          (defaultTargetPlatform == TargetPlatform.windows ||
              defaultTargetPlatform == TargetPlatform.macOS ||
              defaultTargetPlatform == TargetPlatform.linux);

      if (!isDesktop && widget.pickLocalPluginFile == null) {
        scaffoldMessenger.showSnackBar(
          const SnackBar(
            content: Text(
              'File installation is only available on desktop platforms',
            ),
          ),
        );
        return;
      }

      final LocalPluginFileSelection? selection;
      if (widget.pickLocalPluginFile != null) {
        selection = await widget.pickLocalPluginFile!();
      } else {
        final file = await FilePicker.pickFile(
          type: FileType.custom,
          allowedExtensions: ['lua', '3pot', 'o', 'zip'],
        );
        if (file == null) return;
        selection = (name: file.name, bytes: await file.readAsBytes());
      }

      if (selection == null || !mounted) return;
      await _installLocalPluginBytes(selection.name, selection.bytes);
    } catch (e) {
      if (mounted) {
        scaffoldMessenger.showSnackBar(
          SnackBar(
            content: Text('Error selecting file: $e'),
            backgroundColor: theme.colorScheme.error,
          ),
        );
      }
    }
  }

  Future<void> _installLocalPluginBytes(
    String fileName,
    Uint8List fileBytes,
  ) async {
    final scaffoldMessenger = ScaffoldMessenger.of(context);
    final theme = Theme.of(context);
    final galleryCubit = context.read<GalleryCubit>();

    setState(() {
      _isInstallingFile = true;
      _installingFileName = fileName;
    });

    try {
      if (fileName.toLowerCase().endsWith('.zip')) {
        final result = await widget.galleryService.installLocalPluginZip(
          fileBytes,
          fileName,
          distingInstallPlugin:
              (
                name,
                data, {
                onProgress,
                galleryPluginId,
                galleryPluginVersion,
              }) => widget.distingCubit.installPlugin(
                name,
                data,
                onProgress: onProgress,
                galleryPluginId: galleryPluginId,
                galleryPluginVersion: galleryPluginVersion,
              ),
          distingInstallSample: (targetPath, data, {onProgress}) => widget
              .distingCubit
              .installSampleFile(targetPath, data, onProgress: onProgress),
          distingInstallPreset: (targetPath, data, {onProgress}) => widget
              .distingCubit
              .installPresetFile(targetPath, data, onProgress: onProgress),
          selectPresetFolder: _pickPresetFolder,
          onCleanupOutcome: _showCleanupOutcome,
        );

        if (!mounted) return;
        setState(() {
          _isInstallingFile = false;
          _installingFileName = null;
        });

        final presetResult = result.presetResult;
        final presetSummary = presetResult?.formatSummary();
        final statusMessage = presetSummary == null
            ? 'Installed $fileName'
            : 'Installed $fileName · $presetSummary';
        _setLocalInstallSummary(statusMessage);
        if (presetResult != null && presetResult.hasFailures) {
          _showPresetFailureSnackBar(presetResult);
        }
      } else {
        final cleanupOutcome = await widget.distingCubit.installPlugin(
          fileName,
          fileBytes,
          onProgress: (progress) {},
        );

        if (!mounted) return;
        setState(() {
          _isInstallingFile = false;
          _installingFileName = null;
        });
        _showCleanupOutcome(cleanupOutcome);
        _setLocalInstallSummary(
          'Installed $fileName',
          duration: const Duration(seconds: 3),
        );
      }

      if (mounted) {
        galleryCubit.refreshUpdates(
          devicePluginGuids: _getDevicePluginGuids(),
          devicePluginPaths: _getDevicePluginPaths(),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isInstallingFile = false;
          _installingFileName = null;
        });
        scaffoldMessenger.showSnackBar(
          SnackBar(
            content: Text('Failed to install "$fileName": $e'),
            backgroundColor: theme.colorScheme.error,
          ),
        );
      }
    }
  }

  Future<void> _backupPlugins() async {
    final scaffoldMessenger = ScaffoldMessenger.of(context);
    final theme = Theme.of(context);

    try {
      final backupChoice = await _showBackupOptionsDialog();
      if (backupChoice == null) return;

      String? directoryPath;
      if (backupChoice == 'existing') {
        directoryPath = await FilePicker.getDirectoryPath();
      } else if (backupChoice == 'new') {
        directoryPath = await _createNewBackupDirectory();
      }

      if (directoryPath == null) return;

      if (mounted) {
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (context) => _BackupProgressDialog(
            directoryPath: directoryPath!,
            distingCubit: widget.distingCubit,
          ),
        );
      }
    } catch (e) {
      scaffoldMessenger.showSnackBar(
        SnackBar(
          content: Text('Error setting up backup: $e'),
          backgroundColor: theme.colorScheme.error,
        ),
      );
    }
  }

  Future<String?> _showBackupOptionsDialog() async {
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Choose Backup Location'),
        content: const Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('How would you like to organize your backup?'),
            SizedBox(height: 16),
            Text(
              'The backup will maintain the original directory structure:\n'
              '\u2022 programs/lua/\n'
              '\u2022 programs/three_pot/\n'
              '\u2022 programs/plug-ins/',
              style: TextStyle(fontSize: 12),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.of(context).pop('existing'),
            child: const Text('Choose Existing Folder'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop('new'),
            child: const Text('Create New Folder'),
          ),
        ],
      ),
    );
  }

  Future<String?> _createNewBackupDirectory() async {
    final parentPath = await FilePicker.getDirectoryPath();
    if (parentPath == null) return null;

    final folderName = await _showCreateFolderDialog();
    if (folderName == null || folderName.trim().isEmpty) return null;

    try {
      final newDirPath = '$parentPath/$folderName';
      final newDir = Directory(newDirPath);

      if (await newDir.exists()) {
        if (!mounted) return null;
        final useExisting = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Directory Already Exists'),
            content: Text(
              'The folder "$folderName" already exists. Use it for the backup?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('Use Existing'),
              ),
            ],
          ),
        );
        if (useExisting != true) return null;
      } else {
        await newDir.create(recursive: true);
      }

      return newDirPath;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error creating directory: $e'),
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      }
      return null;
    }
  }

  Future<String?> _showCreateFolderDialog() async {
    final controller = TextEditingController();
    final now = DateTime.now();
    controller.text =
        'Disting_NT_Backup_${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Create Backup Folder'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Enter a name for the new backup folder:'),
            const SizedBox(height: 16),
            DigitShortcutBlocker(
              child: TextField(
                controller: controller,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Folder Name',
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (value) => Navigator.of(context).pop(value.trim()),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: const Text('Create'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmReboot() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reboot Disting NT?'),
        content: const Text(
          'This will reboot the Disting NT device. '
          'This is commonly needed after installing plugins.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Reboot'),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      try {
        await widget.distingCubit.reboot();
        if (mounted) {
          Navigator.of(context).pop(); // Return to main screen
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Reboot failed: $e'),
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
          );
        }
      }
    }
  }

  // --- Collection Dialog ---

  void _showCollectionDialog(GalleryPlugin plugin, GalleryCubit galleryCubit) {
    // Trigger the expansion (download + analyze archive)
    galleryCubit.expandCollection(plugin);

    showDialog(
      context: context,
      builder: (dialogContext) => BlocProvider.value(
        value: galleryCubit,
        child: BlocBuilder<GalleryCubit, GalleryState>(
          builder: (context, state) {
            final expansion = (state is GalleryLoaded)
                ? state.expandedCollections[plugin.id]
                : null;

            final screenHeight = MediaQuery.of(context).size.height;

            return Dialog(
              insetPadding: const EdgeInsets.symmetric(
                horizontal: 24,
                vertical: 24,
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: 480,
                  maxHeight: screenHeight * 0.5,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Title bar with close button
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          const Icon(Icons.folder_open, size: 22),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              plugin.name,
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                          ),
                          SizedBox(
                            width: 32,
                            height: 32,
                            child: IconButton(
                              padding: EdgeInsets.zero,
                              iconSize: 20,
                              icon: const Icon(
                                Icons.close,
                                semanticLabel: 'Close',
                              ),
                              onPressed: () {
                                galleryCubit.collapseCollection(plugin.id);
                                Navigator.of(dialogContext).pop();
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                    // Content — animates between loading and loaded
                    Flexible(
                      child: AnimatedSize(
                        duration: const Duration(milliseconds: 300),
                        curve: Curves.easeInOut,
                        alignment: Alignment.topCenter,
                        child: expansion == null
                            ? const Padding(
                                padding: EdgeInsets.all(24),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    ),
                                    SizedBox(width: 12),
                                    Text('Loading collection contents...'),
                                  ],
                                ),
                              )
                            : CollectionExpansionPanel(
                                expansion: expansion,
                                pluginId: plugin.id,
                                installDisabled: false,
                                fillHeight: true,
                                onTogglePlugin: (index) => context
                                    .read<GalleryCubit>()
                                    .toggleCollectionPlugin(plugin.id, index),
                                onSelectAll: (selected) => context
                                    .read<GalleryCubit>()
                                    .selectAllCollectionPlugins(
                                      plugin.id,
                                      selected,
                                    ),
                                onInstall: (selected) {
                                  Navigator.of(dialogContext).pop();
                                  _doInstallCollectionPlugins(
                                    plugin.id,
                                    selected,
                                  );
                                },
                              ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    ).then((_) {
      // Clean up expansion state when dialog closes
      galleryCubit.collapseCollection(plugin.id);
    });
  }

  // --- README ---

  Future<void> _showReadmeDialog(GalleryPlugin plugin) async {
    try {
      String readmeUrl = plugin.repository.url;
      if (!readmeUrl.contains('#readme')) {
        readmeUrl = readmeUrl.endsWith('/')
            ? '$readmeUrl#readme'
            : '$readmeUrl#readme';
      }

      final uri = Uri.parse(readmeUrl);
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      } else {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('Could not open $readmeUrl')));
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error opening documentation: $e')),
        );
      }
    }
  }

  // --- Drag and Drop ---

  void _handleDragEntered(DropEventDetails details) {
    setState(() => _isDragOver = true);
  }

  void _handleDragExited(DropEventDetails details) {
    setState(() => _isDragOver = false);
  }

  void _handleDragDone(DropDoneDetails details) {
    setState(() => _isDragOver = false);

    final allowedExtensions = {'.lua', '.3pot', '.o', '.zip'};
    final validFiles = details.files.where((file) {
      final extension = file.path.toLowerCase().split('.').last;
      return allowedExtensions.contains('.$extension');
    }).toList();

    if (validFiles.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'Please drop valid plugin files (.lua, .3pot, .o, or .zip)',
          ),
          backgroundColor: context.appColors.warning.color,
        ),
      );
      return;
    }

    if (validFiles.length > 1) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Please drop only one file at a time'),
          backgroundColor: context.appColors.warning.color,
        ),
      );
      return;
    }

    _installDroppedFile(validFiles.first);
  }

  Future<void> _installDroppedFile(XFile file) async {
    try {
      final fileBytes = await file.readAsBytes();
      if (!mounted) return;
      await _installLocalPluginBytes(file.name, fileBytes);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to install "${file.name}": $e'),
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      }
    }
  }

  Widget _buildDragOverlay() {
    return Container(
      color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.1),
      child: Center(
        child: Container(
          padding: const EdgeInsets.all(32),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: Theme.of(context).colorScheme.primary,
              width: 2,
            ),
            boxShadow: [
              BoxShadow(
                color: Theme.of(context).colorScheme.shadow
                    .withValues(alpha: 0.1),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.cloud_upload_outlined,
                size: 64,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 16),
              Text(
                'Drop plugin files here to install',
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  color: Theme.of(context).colorScheme.primary,
                  fontWeight: FontWeight.bold,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                'Supports .lua, .3pot, .o, and .zip files',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurface
                      .withValues(alpha: 0.7),
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildInstallOverlay() {
    final label = _installingFileName == null
        ? 'Installing plugin...'
        : 'Installing "$_installingFileName"...';
    return Container(
      color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.9),
      child: Center(
        child: Container(
          padding: const EdgeInsets.all(32),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface,
            borderRadius: BorderRadius.circular(16),
            boxShadow: [
              BoxShadow(
                color: Theme.of(context).colorScheme.shadow
                    .withValues(alpha: 0.1),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(
                label,
                style: Theme.of(context).textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                'This may take a few moments',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurface
                      .withValues(alpha: 0.7),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // --- Helpers ---

  IconData _getIconData(String iconName) {
    switch (iconName.toLowerCase()) {
      case 'audio_file':
        return Icons.audio_file;
      case 'graphic_eq':
        return Icons.graphic_eq;
      case 'piano':
        return Icons.piano;
      case 'queue_music':
        return Icons.queue_music;
      case 'tune':
        return Icons.tune;
      case 'extension':
        return Icons.extension;
      default:
        return Icons.category;
    }
  }
}

class _InstallResult extends StatelessWidget {
  const _InstallResult({super.key, required this.status});

  final PluginInstallStatus status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final failed = status.phase == PluginInstallPhase.failed;
    final color = failed ? theme.colorScheme.error : theme.colorScheme.primary;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            if (failed)
              Icon(Icons.error, size: 18, color: color)
            else
              TweenAnimationBuilder<double>(
                duration: const Duration(milliseconds: 400),
                tween: Tween(begin: 0, end: 1),
                curve: Curves.elasticOut,
                builder: (context, scale, child) =>
                    Transform.scale(scale: scale, child: child),
                child: Icon(Icons.check_circle, size: 20, color: color),
              ),
            const SizedBox(width: 6),
            Text(
              failed ? 'Failed' : 'Installed',
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ],
        ),
        if (status.errorMessage case final message?) ...[
          const SizedBox(height: 2),
          Text(
            message,
            style: theme.textTheme.bodySmall?.copyWith(color: color),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ] else if (status.summaryMessage case final summary?) ...[
          const SizedBox(height: 2),
          Tooltip(
            message: summary,
            child: Text(
              summary,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ],
    );
  }
}

/// Backup progress dialog
class _BackupProgressDialog extends StatefulWidget {
  final String directoryPath;
  final DistingCubit distingCubit;

  const _BackupProgressDialog({
    required this.directoryPath,
    required this.distingCubit,
  });

  @override
  State<_BackupProgressDialog> createState() => _BackupProgressDialogState();
}

class _BackupProgressDialogState extends State<_BackupProgressDialog> {
  double _progress = 0.0;
  String _currentFile = 'Preparing...';
  bool _isComplete = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _startBackup();
  }

  Future<void> _startBackup() async {
    try {
      await widget.distingCubit.backupPlugins(
        widget.directoryPath,
        onProgress: (progress, currentFile) {
          if (mounted) {
            setState(() {
              _progress = progress;
              _currentFile = currentFile;
              _isComplete = progress >= 1.0;
            });
          }
        },
      );

      if (mounted && !_isComplete) {
        setState(() {
          _isComplete = true;
          _currentFile = 'Backup completed successfully';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = e.toString());
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Backing Up Plugins'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Backup location: ${widget.directoryPath}'),
          const SizedBox(height: 16),
          LinearProgressIndicator(value: _progress),
          const SizedBox(height: 8),
          Text(
            _currentFile,
            style: Theme.of(context).textTheme.bodySmall,
            textAlign: TextAlign.center,
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              'Error: $_error',
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: Theme.of(context).colorScheme.error),
            ),
          ],
        ],
      ),
      actions: [
        if (_isComplete || _error != null)
          TextButton(
            onPressed: () {
              Navigator.of(context).pop();
              if (mounted && _error != null) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('Backup failed: $_error'),
                    backgroundColor: Theme.of(context).colorScheme.error,
                  ),
                );
              }
            },
            child: const Text('Close'),
          ),
      ],
    );
  }
}
