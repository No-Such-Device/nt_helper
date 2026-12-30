part of 'gallery_cubit.dart';

@freezed
class GalleryState with _$GalleryState {
  const factory GalleryState.initial() = GalleryInitial;

  const factory GalleryState.loading() = GalleryLoading;

  const factory GalleryState.loaded({
    required Gallery gallery,
    required List<GalleryPlugin> filteredPlugins,
    required String searchQuery,
    String? selectedCategory,
    GalleryPluginType? selectedType,
    required bool showFeaturedOnly,
    required bool showVerifiedOnly,
    @Default({}) Map<String, PluginUpdateInfo> updateInfo,
    @Default(false) bool isRefreshing,
    @Default({}) Map<String, PluginInstallStatus> installStatuses,
    @Default(0) int installBatchSize,
    @Default(0) int installFailures,
    @Default(0) int batchPresetsInstalled,
    @Default(0) int batchPresetsSkipped,
    @Default(0) int batchPresetsFailed,
    @Default({}) Map<String, CollectionExpansion> expandedCollections,
  }) = GalleryLoaded;

  const factory GalleryState.unavailable(
    String message, {
    @Default(false) bool retrying,
  }) = GalleryUnavailable;

  const factory GalleryState.error(String message) = GalleryError;
}

extension GalleryInstallProgress on GalleryLoaded {
  int get pendingInstalls => installStatuses.values
      .where(
        (status) =>
            status.phase != PluginInstallPhase.completed &&
            status.phase != PluginInstallPhase.failed,
      )
      .length;
}
