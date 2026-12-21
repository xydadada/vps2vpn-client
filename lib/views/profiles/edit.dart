import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/l10n/l10n.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/pages/editor.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/core.dart';
import 'package:fl_clash/providers/database.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum _ProfileField { label, url, autoUpdateInterval }

class EditProfileView extends ConsumerStatefulWidget {
  final Profile profile;

  const EditProfileView({super.key, required this.profile});

  @override
  ConsumerState<EditProfileView> createState() => _EditProfileViewState();
}

class _EditProfileViewState extends ConsumerState<EditProfileView> {
  late final Profile _opened;
  late final Object? _source;
  late final TextEditingController _labelController;
  late final TextEditingController _urlController;
  late final TextEditingController _ageSecretKeyController;
  late final TextEditingController _autoUpdateDurationController;
  late bool _autoUpdate;
  bool _attempted = false;
  final _fileInfoNotifier = ValueNotifier<FileInfo?>(null);
  late SetupAction _setupAction;
  Uint8List? _fileData;

  @override
  void initState() {
    super.initState();
    _opened = widget.profile;
    _source = _opened.type == ProfileType.url
        ? ref.read(profilesProvider.notifier).sourceIdentity(_opened.id)
        : null;
    _labelController = TextEditingController(text: widget.profile.label);
    _urlController = TextEditingController(text: widget.profile.url);
    _ageSecretKeyController = TextEditingController(
      text: widget.profile.ageSecretKey,
    );
    _autoUpdate = widget.profile.autoUpdate;
    _autoUpdateDurationController = TextEditingController(
      text: widget.profile.autoUpdateDuration.inMinutes.toString(),
    );
    _setupAction = ref.read(setupActionProvider.notifier);
    _updateFileInfo();
  }

  Future<void> _updateFileInfo() async {
    final file = await _opened.fileForRead;
    final fileInfo = await file.getFileInfo();
    if (!mounted) {
      return;
    }
    _fileInfoNotifier.value = fileInfo ?? const FileInfo(size: 0);
  }

  ({_ProfileField field, String message})? _issue(
    AppLocalizations appLocalizations,
  ) {
    final labelError = validateProfileName(
      appLocalizations,
      _labelController.text,
    );
    if (labelError != null) {
      return (field: _ProfileField.label, message: labelError);
    }
    if (widget.profile.type != ProfileType.url) {
      return null;
    }
    final url = _urlController.text;
    if (url.isEmpty) {
      return (
        field: _ProfileField.url,
        message: appLocalizations.profileUrlNullValidationDesc,
      );
    }
    if (!url.isUrl) {
      return (
        field: _ProfileField.url,
        message: appLocalizations.profileUrlInvalidValidationDesc,
      );
    }
    if (!_autoUpdate) {
      return null;
    }
    final interval = _autoUpdateDurationController.text;
    if (interval.isEmpty) {
      return (
        field: _ProfileField.autoUpdateInterval,
        message: appLocalizations.profileAutoUpdateIntervalNullValidationDesc,
      );
    }
    if ((int.tryParse(interval) ?? 0) <= 0) {
      return (
        field: _ProfileField.autoUpdateInterval,
        message:
            appLocalizations.profileAutoUpdateIntervalInvalidValidationDesc,
      );
    }
    return null;
  }

  void _handleChanged(String _) {
    if (_attempted) {
      setState(() {});
    }
  }

  Future<void> _handleConfirm() async {
    if (_issue(context.appLocalizations) != null) {
      setState(() {
        _attempted = true;
      });
      return;
    }
    final appLocalizations = context.appLocalizations;
    final owner = ref.read(profilesProvider.notifier);
    final profilesAction = ref.read(profilesActionProvider.notifier);
    final key = _ageSecretKeyController.text.trim();
    final url = _urlController.text;
    final label = _labelController.text;
    final autoUpdate = _autoUpdate;
    final interval = int.tryParse(_autoUpdateDurationController.text);
    final intervalEdited =
        interval != null &&
        interval > 0 &&
        interval != _opened.autoUpdateDuration.inMinutes;
    final fileData = _fileData;
    final sourceEdited = url != _opened.url || key != _opened.ageSecretKey;
    var disableAutoUpdate = false;

    Profile? mergeEdits() {
      if (!mounted) return null;
      final current = ref.read(profilesProvider).getProfile(_opened.id);
      if (current == null || current.type != _opened.type) return null;
      if ((sourceEdited || fileData != null) &&
          (current.url != _opened.url ||
              current.ageSecretKey != _opened.ageSecretKey ||
              (_source != null &&
                  !identical(owner.sourceIdentity(_opened.id), _source)))) {
        return null;
      }
      return current.copyWith(
        url: sourceEdited ? url : current.url,
        ageSecretKey: sourceEdited ? key : current.ageSecretKey,
        label: label == _opened.label ? current.label : label,
        autoUpdate:
            !disableAutoUpdate &&
            (autoUpdate == _opened.autoUpdate
                ? current.autoUpdate
                : autoUpdate),
        autoUpdateDuration: intervalEdited
            ? Duration(minutes: interval)
            : current.autoUpdateDuration,
        userAutoUpdateDuration:
            current.userAutoUpdateDuration || intervalEdited,
      );
    }

    final profile = mergeEdits();
    if (profile == null) {
      dialogs.showBanner(appLocalizations.profileEditConflict);
      return;
    }
    if (fileData != null) {
      if (profile.type == ProfileType.url && profile.autoUpdate) {
        disableAutoUpdate =
            await dialogs.showMessage(
              title: appLocalizations.tip,
              message: TextSpan(text: appLocalizations.profileHasUpdate),
            ) ==
            true;
        if (!mounted) return;
      }
      Profile checked() =>
          mergeEdits() ??
          (throw MessageException(appLocalizations.profileEditConflict));
      final saved = await globalState.safeRun(() async {
        final result = await checked().saveFile(
          fileData,
          validate: (path, key) =>
              ref.read(coreHandlerProvider).validateProfile(path, key),
          checkCommit: checked,
        );
        profilesAction.putEditedFile(
          checked().copyWith(lastUpdateDate: result.lastUpdateDate),
        );
        return true;
      });
      if (saved != true) return;
    } else if (!sourceEdited) {
      profilesAction.putProfile(profile);
    } else {
      unawaited(
        globalState.safeRun(() => profilesAction.changeProfileSource(profile)),
      );
    }
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  void _setAutoUpdate(bool value) {
    if (_autoUpdate == value) return;
    setState(() {
      _autoUpdate = value;
    });
  }

  Future<void> _handleSaveEdit(BuildContext context, Uint8List data) async {
    final validation = await globalState.safeRun(
      () async => (
        issue: await ref
            .read(profilesActionProvider.notifier)
            .validateConfigWithData(data),
      ),
      silence: false,
    );
    if (validation == null) return;
    final issue = validation.issue;
    if (issue != null) {
      unawaited(
        dialogs.showAlert(
          title: currentAppLocalizations.tip,
          message: TextSpan(text: issue),
        ),
      );
      return;
    }
    if (context.mounted) {
      Navigator.of(context).pop(data);
    }
  }

  Future<void> _editProfileFile() async {
    final title = widget.profile.label.takeFirstValid([
      widget.profile.id.toString(),
    ]);
    final fileData = _fileData;
    final editorPage = EditorPage(
      title: title,
      load: () async => fileData != null
          ? CodeForgeDocument.fromUtf8(fileData)
          : openEditorFile(
              await appPath.getProfilePath(widget.profile.id.toString()),
            ),
      onSave: (context, _, content) async {
        final data = await content.readBytes();
        if (context.mounted) {
          await _handleSaveEdit(context, data);
        }
      },
      onPop: (context, _, content) async {
        final res = await dialogs.showMessage(
          title: title,
          message: TextSpan(text: context.appLocalizations.hasCacheChange),
        );
        if (res != true || !context.mounted) {
          return true;
        }
        final data = await content.readBytes();
        if (context.mounted) {
          unawaited(_handleSaveEdit(context, data));
        }
        return false;
      },
    );
    final data = await pushNestedPage<Uint8List>(context, editorPage);
    if (data == null || !mounted) {
      return;
    }
    setState(() {
      _fileData = data;
    });
    _fileInfoNotifier.value = _fileInfoNotifier.value?.copyWith(
      size: _fileData?.length ?? 0,
      lastModified: DateTime.now(),
    );
  }

  Future<void> _uploadProfileFile() async {
    final platformFile = await globalState.safeRun(picker.pickerFile);
    if (platformFile == null) return;
    final fileData = await platformFile.readBytes();
    if (!mounted) {
      return;
    }
    setState(() {
      _fileData = fileData;
    });
    _fileInfoNotifier.value = _fileInfoNotifier.value?.copyWith(
      size: _fileData?.length ?? 0,
      lastModified: DateTime.now(),
    );
  }

  Future<void> _handleBack() async {
    final appLocalizations = context.appLocalizations;
    final res = await dialogs.showMessage(
      title: appLocalizations.tip,
      message: TextSpan(text: appLocalizations.fileIsUpdate),
    );
    if (res == true) {
      unawaited(_handleConfirm());
    } else {
      if (mounted) {
        Navigator.of(context).pop();
      }
    }
  }

  @override
  void dispose() {
    _labelController.dispose();
    _urlController.dispose();
    _ageSecretKeyController.dispose();
    _fileInfoNotifier.dispose();
    _autoUpdateDurationController.dispose();
    super.dispose();
    _setupAction.autoApplyProfile();
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final isUrl = widget.profile.type == ProfileType.url;
    final issue = _attempted ? _issue(appLocalizations) : null;
    final sections = [
      generateSection(
        items: [
          _ProfileNameField(
            controller: _labelController,
            invalid: issue?.field == _ProfileField.label,
            onChanged: _handleChanged,
          ),
          if (isUrl)
            _ProfileUrlField(
              controller: _urlController,
              invalid: issue?.field == _ProfileField.url,
              onChanged: _handleChanged,
            ),
          _AgeSecretKeyField(controller: _ageSecretKeyController),
        ],
      ),
      if (isUrl)
        generateSection(
          items: [
            DecorationListItem(
              title: Text(appLocalizations.autoUpdate),
              onPressed: () => _setAutoUpdate(!_autoUpdate),
              trailing: Switch(value: _autoUpdate, onChanged: _setAutoUpdate),
            ),
            if (_autoUpdate)
              _AutoUpdateIntervalField(
                controller: _autoUpdateDurationController,
                invalid: issue?.field == _ProfileField.autoUpdateInterval,
                onChanged: _handleChanged,
              ),
          ],
        ),
      generateSection(
        items: [
          _ProfileFileItem(
            fileInfoNotifier: _fileInfoNotifier,
            remote: isUrl,
            onEdit: _editProfileFile,
            onUpload: _uploadProfileFile,
          ),
        ],
      ),
    ];
    return FocusTraversalGroup(
      policy: PageTraversalPolicy(),
      child: PageFocusScope(
        child: PopGuard(
          onPop: _fileData == null
              ? null
              : (_) {
                  _handleBack();
                  return false;
                },
          child: Scaffold(
            title: appLocalizations.edit,
            confirmationAction: IconButtonData(
              glyph: AppGlyphs.check,
              onPressed: _handleConfirm,
              tooltip: appLocalizations.save,
            ),
            body: Builder(
              builder: (context) => ListView(
                padding: const EdgeInsets.symmetric(horizontal: 16).copyWith(
                  top: context.sectionsTopPadding,
                  bottom: context.bottomInset + 16,
                ),
                children: [
                  ErrorBanner(message: issue?.message),
                  ...sections,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String? validateProfileName(AppLocalizations appLocalizations, String? value) {
  if (value == null || value.isEmpty) {
    return appLocalizations.profileNameNullValidationDesc;
  }
  return null;
}

Future<void> renameProfile(
  BuildContext context,
  WidgetRef ref,
  Profile profile, {
  bool selectAll = false,
}) async {
  final appLocalizations = context.appLocalizations;
  final profilesAction = ref.read(profilesActionProvider.notifier);
  final label = await dialogs.showCommonDialog<String>(
    child: InputDialog(
      title: appLocalizations.rename,
      labelText: appLocalizations.name,
      value: profile.label,
      selectAll: selectAll,
      inputFormatters: TextInputLimits.limit(TextInputLimits.name),
      validator: (value) => validateProfileName(appLocalizations, value),
    ),
  );
  if (label == null || label == profile.label || !context.mounted) {
    return;
  }
  final current = ref.read(profilesProvider).getProfile(profile.id);
  if (current == null) {
    return;
  }
  profilesAction.putProfile(current.copyWith(label: label));
}

class _ProfileInputRow extends StatelessWidget {
  const _ProfileInputRow({
    required this.title,
    required this.field,
    this.invalid = false,
  });

  final String title;
  final Widget Function(TextAlign alignment) field;
  final bool invalid;

  @override
  Widget build(BuildContext context) {
    return WidthBuilder(
      builder: (context, width) {
        if (width >= 368.ap(context)) {
          return FormRow(
            title: title,
            invalid: invalid,
            trailing: field(TextAlign.end),
          );
        }
        return DecorationListItem(
          invalid: invalid,
          minVerticalPadding: 0,
          title: Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(title, style: context.listCaptionStyle),
                ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 44),
                  child: field(TextAlign.start),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ProfileNameField extends StatelessWidget {
  const _ProfileNameField({
    required this.controller,
    required this.invalid,
    required this.onChanged,
  });

  final TextEditingController controller;
  final bool invalid;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    return _ProfileInputRow(
      title: appLocalizations.name,
      invalid: invalid,
      field: (alignment) => FormRowTextField(
        textAlign: alignment,
        controller: controller,
        hintText: appLocalizations.required,
        textInputAction: TextInputAction.next,
        maxLines: alignment == TextAlign.start ? 2 : 1,
        inputFormatters: [
          FilteringTextInputFormatter.singleLineFormatter,
          ...TextInputLimits.limit(TextInputLimits.name),
        ],
        onChanged: onChanged,
      ),
    );
  }
}

class _ProfileUrlField extends StatelessWidget {
  const _ProfileUrlField({
    required this.controller,
    required this.invalid,
    required this.onChanged,
  });

  final TextEditingController controller;
  final bool invalid;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    return _ProfileInputRow(
      title: appLocalizations.url,
      invalid: invalid,
      field: (alignment) => FormRowTextField(
        textAlign: alignment,
        controller: controller,
        hintText: appLocalizations.required,
        keyboardType: TextInputType.url,
        textInputAction: TextInputAction.next,
        autocorrect: false,
        maxLines: alignment == TextAlign.start ? 4 : 1,
        inputFormatters: [
          FilteringTextInputFormatter.singleLineFormatter,
          ...TextInputLimits.limit(TextInputLimits.url),
        ],
        onChanged: onChanged,
      ),
    );
  }
}

class _AgeSecretKeyField extends StatelessWidget {
  const _AgeSecretKeyField({required this.controller});

  final TextEditingController controller;

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    return _ProfileInputRow(
      title: appLocalizations.ageSecretKey,
      field: (alignment) => FormRowSecretTextField(
        textAlign: alignment,
        controller: controller,
        hintText: appLocalizations.optional,
        textInputAction: TextInputAction.next,
      ),
    );
  }
}

class _AutoUpdateIntervalField extends StatelessWidget {
  const _AutoUpdateIntervalField({
    required this.controller,
    required this.invalid,
    required this.onChanged,
  });

  final TextEditingController controller;
  final bool invalid;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    return _ProfileInputRow(
      title: appLocalizations.autoUpdateInterval,
      invalid: invalid,
      field: (alignment) => Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 8,
        children: [
          Flexible(
            child: FormRowTextField(
              textAlign: alignment,
              controller: controller,
              hintText: appLocalizations.required,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.next,
              inputFormatters: TextInputLimits.digitsOnly(
                TextInputLimits.interval,
              ),
              onChanged: onChanged,
            ),
          ),
          Text(appLocalizations.minutes, style: context.listCaptionStyle),
        ],
      ),
    );
  }
}

class _ProfileFileItem extends StatelessWidget {
  const _ProfileFileItem({
    required this.fileInfoNotifier,
    required this.remote,
    required this.onEdit,
    required this.onUpload,
  });

  final ValueNotifier<FileInfo?> fileInfoNotifier;
  final bool remote;
  final VoidCallback onEdit;
  final VoidCallback onUpload;

  Widget _buildSubtitle(BuildContext context, FileInfo fileInfo) {
    final style = context.listCaptionStyle;
    if (remote && fileInfo.size == 0) {
      return Text(context.appLocalizations.profileNotDownloaded, style: style);
    }
    final lastModified = fileInfo.lastModified;
    if (lastModified == null) {
      return Text(context.appLocalizations.unknown, style: style);
    }
    return LastUpdateTimeText(lastUpdateDate: lastModified, style: style);
  }

  List<PopupMenuItem> _menuItems(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    return [
      PopupMenuItem(
        glyph: AppGlyphs.edit,
        label: appLocalizations.edit,
        onPressed: onEdit,
      ),
      PopupMenuItem(
        glyph: AppGlyphs.upload,
        label: appLocalizations.upload,
        onPressed: onUpload,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    return ValueListenableBuilder<FileInfo?>(
      valueListenable: fileInfoNotifier,
      builder: (context, fileInfo, _) {
        return FadeThroughBox(
          alignment: Alignment.centerLeft,
          child: fileInfo == null
              ? Container()
              : ContextMenuRegion(
                  menuItems: _menuItems(context),
                  child: DecorationListItem(
                    contentPadding: const EdgeInsets.only(left: 16),
                    title: Text(appLocalizations.profile),
                    subtitle: _buildSubtitle(context, fileInfo),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!remote || fileInfo.size != 0)
                          Text(
                            fileInfo.size.traffic.show,
                            style: context.listCaptionStyle,
                          ),
                        const DisclosureIndicator(),
                      ],
                    ),
                    onPressed: onEdit,
                  ),
                ),
        );
      },
    );
  }
}
