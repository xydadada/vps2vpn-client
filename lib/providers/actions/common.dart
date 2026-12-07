part of '../action.dart';

@Riverpod(keepAlive: true)
class CommonAction extends _$CommonAction {
  CoreController get _core => ref.read(coreHandlerProvider);
  bool _isUpdatingTraffic = false;
  bool _isInstallingUpdate = false;
  CancelToken? _updateCancelToken;

  @override
  void build() {}

  void toggleRunning() {
    final running = !ref.read(isStartProvider);
    if (running && ref.read(coreStatusProvider) == CoreStatus.disconnected) {
      ref.read(setupActionProvider.notifier).resumeOnRestart();
      unawaited(
        globalState.safeRun(ref.read(coreActionProvider.notifier).restartCore),
      );
      return;
    }
    unawaited(
      globalState.safeRun(
        () => ref
            .read(setupActionProvider.notifier)
            .setRunning(
              running,
              initialize: running && !ref.read(initProvider),
            ),
      ),
    );
  }

  void updateSpeedStatistics() {
    ref
        .read(appSettingProvider.notifier)
        .update((state) => state.copyWith(showTrayTitle: !state.showTrayTitle));
  }

  void updateMonochromeTrayIcon() {
    ref
        .read(appSettingProvider.notifier)
        .update(
          (state) =>
              state.copyWith(monochromeTrayIcon: !state.monochromeTrayIcon),
        );
  }

  /// The next mode the current UI offers: simple mode cycles between smart
  /// routing and proxy-all, never into direct (see [visibleModes]).
  void updateMode() {
    final modes = visibleModes(
      ref.read(appSettingProvider).advancedMode || vps2vpnUpstreamUi,
    );
    ref.read(patchClashConfigProvider.notifier).update((state) {
      final index = modes.indexOf(state.mode);
      return state.copyWith(mode: modes[(index + 1) % modes.length]);
    });
  }

  Future<void> updateTraffic() async {
    if (_isUpdatingTraffic) {
      return;
    }
    _isUpdatingTraffic = true;
    try {
      final onlyStatisticsProxy = ref.read(
        appSettingProvider.select((state) => state.onlyStatisticsProxy),
      );
      try {
        final snapshot = await _core.getTrafficSnapshot(onlyStatisticsProxy);
        ref.read(trafficsProvider.notifier).addTraffic(snapshot.current);
        ref.read(totalTrafficProvider.notifier).value = snapshot.total;
        return;
      } on CoreMethodException catch (error) {
        if (error.code != 'not_implemented') {
          commonPrint.log(
            'updateTraffic error: $error',
            logLevel: coreFailureLogLevel(error),
          );
          return;
        }
      } catch (error) {
        commonPrint.log(
          'updateTraffic error: $error',
          logLevel: coreFailureLogLevel(error),
        );
        return;
      }
      final [traffic, totalTraffic] = await Future.wait([
        _readTraffic(() => _core.getTraffic(onlyStatisticsProxy)),
        _readTraffic(() => _core.getTotalTraffic(onlyStatisticsProxy)),
      ]);
      if (traffic != null) {
        ref.read(trafficsProvider.notifier).addTraffic(traffic);
      }
      if (totalTraffic != null) {
        ref.read(totalTrafficProvider.notifier).value = totalTraffic;
      }
    } finally {
      _isUpdatingTraffic = false;
    }
  }

  Future<Traffic?> _readTraffic(Future<Traffic> Function() request) async {
    try {
      return await request();
    } catch (error) {
      commonPrint.log(
        'updateTraffic error: $error',
        logLevel: coreFailureLogLevel(error),
      );
      return null;
    }
  }

  Future<bool> autoCheckUpdate() async {
    // vps2vpn: no update source yet. Never ask FlClash's GitHub releases,
    // which would offer to replace this app with upstream FlClash.
    if (vps2vpnUpdatesDisabled) return false;
    if (!ref.read(appSettingProvider).autoCheckUpdate) return false;
    final Map<String, dynamic>? res;
    try {
      res = await request.checkForUpdate();
    } catch (error) {
      commonPrint.log(
        'checkForUpdate failed: ${compactError(error)}',
        logLevel: LogLevel.warning,
      );
      return false;
    }
    await checkUpdateResultHandle(data: res);
    return res != null;
  }

  TextSpan _releaseSpan(BuildContext context, String tagName, String? body) {
    final version = parseReleaseChangelog(body);
    return TextSpan(
      text: '$tagName \n',
      style: AppTextStyle.title2.of(context),
      children: version == null
          ? [
              TextSpan(text: '\n', style: AppTextStyle.subheadline.of(context)),
              for (final submit in parseReleaseBody(body))
                TextSpan(
                  text: '- $submit \n',
                  style: AppTextStyle.subheadline.of(context),
                ),
            ]
          : _changelogSpans(context, version),
    );
  }

  List<TextSpan> _changelogSpans(
    BuildContext context,
    ChangelogVersion version,
  ) {
    return [
      for (final group in version.visibleGroups) ...[
        TextSpan(
          text:
              '\n${changelogGroupTitle(currentAppLocalizations, group.type)}\n',
          style: AppTextStyle.subheadline
              .of(context, emphasized: true)
              .copyWith(
                color: group.type == ChangelogType.breaking
                    ? context.colorScheme.error
                    : context.colorScheme.primary,
              ),
        ),
        for (final entry in group.entries)
          TextSpan(
            text: '• ${entry.text}\n',
            style: AppTextStyle.subheadline.of(context),
          ),
      ],
    ];
  }

  Future<void> checkUpdateResultHandle({
    Map<String, dynamic>? data,
    bool isUser = false,
  }) async {
    if (data != null) {
      final context = globalState.navigatorKey.currentContext!;
      final tag = data['tag_name'] as String;
      final asset = selfUpdateAsset;
      final res = await dialogs.showMessage(
        title: currentAppLocalizations.discoverNewVersion,
        message: _releaseSpan(context, tag, data['body'] as String?),
        confirmText: asset == null
            ? currentAppLocalizations.goDownload
            : currentAppLocalizations.update,
        cancelText: isUser ? null : currentAppLocalizations.noLongerRemind,
      );
      if (res == true) {
        if (asset == null) {
          _openReleasePage();
        } else {
          unawaited(_downloadUpdate(tag, updateAssetName(tag, asset)));
        }
      } else if (!isUser && res == false) {
        ref
            .read(appSettingProvider.notifier)
            .update((state) => state.copyWith(autoCheckUpdate: false));
      }
    } else if (isUser) {
      unawaited(
        dialogs.showAlert(
          title: currentAppLocalizations.checkUpdate,
          message: TextSpan(text: currentAppLocalizations.checkUpdateError),
        ),
      );
    }
  }

  void _openReleasePage() {
    unawaited(
      launchUrl(
        Uri.parse(
          'https://github.com/'
          '${vps2vpnUpdatesDisabled ? vpsReleaseRepository : repository}'
          '/releases/latest',
        ),
      ),
    );
  }

  /// Downloads the latest release for this build even when it is not newer.
  Future<void> testUpdateDownload() async {
    final asset = selfUpdateAsset;
    if (asset == null || ref.read(updateDownloadStateProvider) != null) {
      return;
    }
    final release = await globalState.loadingRun(
      request.latestRelease,
      title: currentAppLocalizations.updateDownloadTest,
      tag: LoadingTag.checkUpdate,
    );
    if (release == null) return;
    final tag = release['tag_name'] as String;
    await _downloadUpdate(tag, updateAssetName(tag, asset));
  }

  Future<void> _downloadUpdate(String tag, String name) async {
    final download = ref.read(updateDownloadStateProvider.notifier);
    if (download.value != null) return;
    final cancelToken = CancelToken();
    _updateCancelToken = cancelToken;
    download.value = UpdateDownloading(tag);
    dialogs.showBanner(currentAppLocalizations.updateDownloadStarted);
    try {
      final directory = await appPath.updateDirPath;
      // Keep the last verified installer until the new one passes its checksum.
      await Directory(directory).create(recursive: true);
      var shown = 0;
      final path = await request.downloadVerifiedRelease(
        tag: tag,
        name: name,
        directory: directory,
        cancelToken: cancelToken,
        onReceiveProgress: (received, total) {
          // Every chunk would otherwise rebuild the status on its own frame.
          final step = total > 0 ? total / 100 : 1 << 20;
          if (received - shown < step && received != total) return;
          shown = received;
          download.value = UpdateDownloading(
            tag,
            received: received,
            total: total,
          );
        },
      );
      download.value = UpdateReady(tag, path);
      dialogs.showBanner(
        currentAppLocalizations.updateReadyTip,
        level: BannerLevel.success,
        onTap: () => unawaited(installUpdate()),
      );
    } catch (error) {
      download.value = null;
      if (error is DioException && CancelToken.isCancel(error)) {
        return;
      }
      commonPrint.log(
        'Update download failed: ${compactError(error)}',
        logLevel: LogLevel.warning,
      );
      await _showUpdateFailure(
        userFacingErrorMessage(error, currentAppLocalizations),
      );
    } finally {
      if (identical(_updateCancelToken, cancelToken)) {
        _updateCancelToken = null;
      }
    }
  }

  void cancelUpdateDownload() {
    _updateCancelToken?.cancel();
  }

  Future<void> discardUpdate() async {
    if (ref.read(updateDownloadStateProvider) is! UpdateReady) return;
    ref.read(updateDownloadStateProvider.notifier).value = null;
    await clearUpdateDownloads();
  }

  Future<void> installUpdate() async {
    if (_isInstallingUpdate || !ref.mounted) return;
    final download = ref.read(updateDownloadStateProvider);
    if (download is! UpdateReady) return;
    final installer = ref.read(updateInstallerProvider);
    bool current() =>
        ref.mounted &&
        identical(ref.read(updateDownloadStateProvider), download);
    _isInstallingUpdate = true;
    Object? held;
    try {
      if (!installer.isAndroid) {
        // Held from before the check until after the launch, so the
        // installer that runs is the one that was checked.
        held = installer.hold(download.path);
        if (held == null) {
          await _showUpdateFailure(currentAppLocalizations.updateInstallFailed);
          return;
        }
      }
      final verified = await installer.verify(download.path);
      if (!current()) return;
      if (!verified) {
        ref.read(updateDownloadStateProvider.notifier).value = null;
        final zh = currentAppLocalizations.localeName.startsWith('zh');
        await _showUpdateFailure(
          zh
              ? '安装包在安装前的复查中没有通过，没有安装。请重新检查更新。'
              : 'The installer failed its check before installing. It was '
                    'not installed. Check for updates again.',
        );
        return;
      }
      if (installer.isAndroid) {
        final status = await installer.installPackage(download.path);
        if (!current()) return;
        ref.read(updateDownloadStateProvider.notifier).value = null;
        if (status != null && packageInstallFailed(status)) {
          await _showUpdateFailure(currentAppLocalizations.updateInstallFailed);
        }
        return;
      }
      final started = installer.runWindows(download.path);
      if (started == true) {
        await ref.read(systemActionProvider.notifier).handleExit();
      } else if (started == false) {
        final zh = currentAppLocalizations.localeName.startsWith('zh');
        await _showUpdateFailure(
          !vps2vpnUpdatesDisabled
              ? currentAppLocalizations.updateInstallFailed
              : zh
              ? '没能开始安装：安装需要管理员同意。请再安装一次，在弹出的窗口里点击「是」；'
                    '如果它要管理员密码而你没有，就到下载页下载安装包，交给这台电脑的管理员安装。'
              : 'The install did not start: it needs an administrator to allow '
                    'it. Try the install again and click "Yes" in the window '
                    'that opens; if it asks for an administrator password you '
                    'do not have, download the installer from the download '
                    "page and ask this computer's administrator to run it.",
        );
      }
    } on Exception {
      if (current()) {
        await _showUpdateFailure(currentAppLocalizations.updateInstallFailed);
      }
    } finally {
      if (held != null) installer.release(held);
      _isInstallingUpdate = false;
    }
  }

  Future<void> _showUpdateFailure(String message) async {
    final res = await dialogs.showMessage(
      title: currentAppLocalizations.updateFailed,
      message: TextSpan(text: message),
      confirmText: currentAppLocalizations.goDownload,
    );
    if (res == true) {
      _openReleasePage();
    }
  }
}
