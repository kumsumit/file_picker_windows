import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:file_picker_platform_interface/file_picker_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart';
import 'package:win32/win32.dart';

import 'file_picker_windows_ffi_types.dart';
import 'file_picker_windows_options.dart';
import 'open_save_file_args.dart';
import 'windows_platform_file.dart';

/// An implementation of [FilePickerPlatform] for Windows.
class FilePickerWindows extends FilePickerPlatform {
  /// Registers this class as the default instance of [FilePickerPlatform].
  static void registerWith() {
    FilePickerPlatform.instance = FilePickerWindows();
  }

  /// Filter string for any file type.
  static const _anyFilter = 'All Files (*.*)\x00*.*\x00\x00';

  /// Filter string for audio file types.
  static const _audioFilter =
      'Audios (*.aac,*.midi,*.mp3,*.ogg,*.wav,*.m4a)\x00*.aac;*.midi;*.mp3;*.ogg;*.wav;*.m4a\x00\x00';

  /// Filter string for image file types.
  static const _imageFilter =
      'Images (*.bmp,*.gif,*.jpeg,*.jpg,*.png,*.webp)\x00*.bmp;*.gif;*.jpeg;*.jpg;*.png;*.webp\x00\x00';

  /// Filter string for media (video and image) file types.
  static const _mediaFilter =
      'Videos (*.avi,*.flv,*.mkv,*.mov,*.mp4,*.mpeg,*.webm,*.wmv)\x00*.avi;*.flv;*.mkv;*.mov;*.mp4;*.mpeg;*.webm;*.wmv\x00Images (*.bmp,*.gif,*.jpeg,*.jpg,*.png)\x00*.bmp;*.gif;*.jpeg;*.jpg;*.png\x00\x00';

  /// Filter string for video file types.
  static const _videoFilter =
      'Videos (*.avi,*.flv,*.mkv,*.mov,*.mp4,*.mpeg,*.webm,*.wmv)\x00*.avi;*.flv;*.mkv;*.mov;*.mp4;*.mpeg;*.webm;*.wmv\x00\x00';

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const FilePickerWindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    final files = await _pickFilesInternal(
      allowMultiple: false,
      dialogTitle: dialogTitle,
      initialDirectory: initialDirectory,
      type: type,
      allowedExtensions: allowedExtensions,
      onFileLoading: onFileLoading,
      compressionQuality: compressionQuality,
      windowsOptions: windowsOptions,
    );
    return files.firstOrNull;
  }

  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const FilePickerWindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    return _pickFilesInternal(
      allowMultiple: true,
      dialogTitle: dialogTitle,
      initialDirectory: initialDirectory,
      type: type,
      allowedExtensions: allowedExtensions,
      onFileLoading: onFileLoading,
      compressionQuality: compressionQuality,
      windowsOptions: windowsOptions,
    );
  }

  Future<List<PlatformFile>> _pickFilesInternal({
    required bool allowMultiple,
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    WindowsOptions windowsOptions = const FilePickerWindowsOptions(),
  }) async {
    final FilePickerWindowsOptions options = switch (windowsOptions) {
      FilePickerWindowsOptions opts => opts,
      _ => const FilePickerWindowsOptions(),
    };

    final port = ReceivePort();
    await Isolate.spawn(
      _callPickFiles,
      OpenSaveFileArgs(
        port: port.sendPort,
        dialogTitle: dialogTitle,
        initialDirectory: initialDirectory,
        type: type,
        allowedExtensions: allowedExtensions,
        allowMultiple: allowMultiple,
        lockParentWindow: options.lockParentWindow,
        parentWindowHandle: options.parentWindowHandle,
      ),
    );

    final fileNames = (await port.first) as List<String>? ?? [];
    if (fileNames.isEmpty) {
      return [];
    }

    return [for (final path in fileNames) WindowsPlatformFile.fromPath(path)];
  }

  @override
  Future<List<String>> pickFileAndDirectoryPaths({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
  }) async {
    final files = await pickFiles(
      dialogTitle: dialogTitle,
      initialDirectory: initialDirectory,
      type: type,
      allowedExtensions: allowedExtensions,
    );
    return files.map((e) => e.uri.path).toList();
  }

  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    String? initialDirectory,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const FilePickerWindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    final FilePickerWindowsOptions options = switch (windowsOptions) {
      FilePickerWindowsOptions opts => opts,
      _ => const FilePickerWindowsOptions(),
    };

    return compute(_getDirectoryPathIsolate, {
      'dialogTitle': dialogTitle,
      'initialDirectory': initialDirectory,
      'lockParentWindow': options.lockParentWindow,
      'parentWindowHandle': options.parentWindowHandle,
    });
  }

  /// Runs [IFileOpenDialog] inside a separate isolate to prompt for a directory path.
  static String? _getDirectoryPathIsolate(Map<String, Object?> args) {
    String? dialogTitle = args['dialogTitle'] as String?;
    String? initialDirectory = args['initialDirectory'] as String?;
    bool lockParentWindow = args['lockParentWindow'] as bool? ?? false;
    int? parentWindowHandle = args['parentWindowHandle'] as int?;

    final hr = CoInitializeEx(
      COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE,
    );

    if (hr.isError) {
      throw WindowsException(hr);
    }

    try {
      return using((arena) {
        final fileDialog = arena.com<IFileOpenDialog>(FileOpenDialog);

        final options =
            fileDialog.getOptions() |
            FOS_PICKFOLDERS |
            FOS_FORCEFILESYSTEM |
            FOS_NOCHANGEDIR;
        fileDialog.setOptions(FILEOPENDIALOGOPTIONS(options));

        fileDialog.setTitle(arena.pcwstr(dialogTitle ?? 'Select Folder'));

        if (initialDirectory != null) {
          final item = arena.adopt(
            SHCreateItemFromParsingName<IShellItem>(
              arena.pcwstr(initialDirectory),
              null,
            ),
          );
          fileDialog.setFolder(item);
        }

        try {
          HWND? parentHwnd;
          if (lockParentWindow) {
            parentHwnd = parentWindowHandle != null
                ? Pointer.fromAddress(parentWindowHandle) as HWND
                : GetForegroundWindow();
          }
          fileDialog.show(parentHwnd);
        } on WindowsException catch (e) {
          if (e.hr == HRESULT_FROM_WIN32(ERROR_CANCELLED)) {
            return null;
          }
          rethrow;
        }

        final selectedItem = fileDialog.getResult();
        if (selectedItem == null) {
          return null;
        }

        final item = arena.adopt(selectedItem);
        final pathPtr = item.getDisplayName(SIGDN_FILESYSPATH);
        try {
          return pathPtr.toDartString();
        } finally {
          CoTaskMemFree(pathPtr);
        }
      });
    } finally {
      CoUninitialize();
    }
  }

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    Function(FilePickerStatus)? onFileSaving,
    WindowsOptions windowsOptions = const FilePickerWindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    final FilePickerWindowsOptions options = switch (windowsOptions) {
      FilePickerWindowsOptions opts => opts,
      _ => const FilePickerWindowsOptions(),
    };

    final port = ReceivePort();
    await Isolate.spawn(
      _callSaveFile,
      OpenSaveFileArgs(
        port: port.sendPort,
        defaultFileName: fileName,
        dialogTitle: dialogTitle,
        initialDirectory: initialDirectory,
        lockParentWindow: options.lockParentWindow,
        confirmOverwrite: true,
        parentWindowHandle: options.parentWindowHandle,
      ),
    );

    final savedFilePath = (await port.first) as String?;
    if (savedFilePath != null) {
      final file = File(savedFilePath);
      await file.writeAsBytes(bytes);
      return Uri.file(savedFilePath);
    }

    return null;
  }

  /// Converts a [FileType] enum and allowed extension list into a null-terminated
  /// Win32 file filter string for `OPENFILENAMEW`.
  String fileTypeToFileFilter(FileType type, List<String>? allowedExtensions) {
    if (type == FileType.custom &&
        (allowedExtensions == null || allowedExtensions.isEmpty)) {
      throw ArgumentError(
        'If type is set to FileType.custom, allowedExtensions cannot be null or empty.',
      );
    }
    return switch (type) {
      FileType.any => _anyFilter,
      FileType.audio => _audioFilter,
      FileType.custom =>
        'Files (*.${allowedExtensions!.join(',*.')})\x00*.${allowedExtensions.join(';*.')}\x00\x00',
      FileType.image => _imageFilter,
      FileType.media => _mediaFilter,
      FileType.video => _videoFilter,
    };
  }

  /// Validates that a file name does not contain reserved Win32 characters.
  void validateFileName(String fileName) {
    if (fileName.contains(RegExp(r'[<>:/\\|?*"]'))) {
      throw ArgumentError(
        'Reserved characters may not be used in file names. See: https://docs.microsoft.com/en-us/windows/win32/fileio/naming-a-file#naming-conventions',
      );
    }
  }

  /// Extracts the list of selected files from the Win32 API struct [OPENFILENAMEW].
  ///
  /// After the user has closed the file picker dialog, Win32 API sets the property
  /// `lpstrFile` of [OPENFILENAMEW] to the user's selection. This property contains
  /// a string terminated by two `null` characters. If the user has selected only one
  /// file, then the returned string contains the absolute file path, e. g.
  /// `C:\Users\John\file1.jpg\x00\x00`. If the user has selected more than one file,
  /// then the returned string contains the directory of the selected files, followed
  /// by a `null` character, followed by the file names each separated by a `null`
  /// character, e.g. `C:\Users\John\x00file1.jpg\x00file2.jpg\x00file3.jpg\x00\x00`.
  ///
  /// `isResultFromSaveFileDialog` allows to handle the result of the save-file
  /// dialog differently because somehow, if the save-file dialog is invoked with a
  /// long default file name (e.g. `abcdefghijklmnopqrstuvxyz0123456789.png`) and the
  /// user changed the file name to a short one (e.g. `test.txt`), then the field
  /// `lpstrFile` not only contains the selected file `test.txt` but also, separated
  /// by only one `null` character, some remaining part of the originally given default
  /// file name.
  List<String> extractSelectedFilesFromOpenFileNameW(
    OPENFILENAMEW openFileNameW, {
    bool isResultFromSaveFileDialog = false,
  }) {
    final List<String> filePaths = [];
    final buffer = StringBuffer();
    final fileUnits = openFileNameW.lpstrFile.cast<Uint16>();
    int i = 0;
    bool lastCharWasNull = false;
    while (true) {
      final char = fileUnits[i];
      final currentCharIsNull = char == 0;
      if (currentCharIsNull && lastCharWasNull) {
        break;
      }

      if (currentCharIsNull) {
        filePaths.add(buffer.toString());
        buffer.clear();
        lastCharWasNull = true;

        if (isResultFromSaveFileDialog) {
          break;
        }
      } else {
        lastCharWasNull = false;
        buffer.writeCharCode(char);
      }
      i++;
    }

    if (filePaths.length > 1) {
      final String directoryPath = filePaths.removeAt(0);
      return [for (final filePath in filePaths) join(directoryPath, filePath)];
    }

    return filePaths;
  }

  /// Top-level isolate callback to invoke [_pickFiles].
  static void _callPickFiles(OpenSaveFileArgs args) {
    args.port.send(_pickFilesWithCommonItemDialog(args));
  }

  /// Top-level isolate callback to invoke [_saveFile].
  static void _callSaveFile(OpenSaveFileArgs args) {
    args.port.send(_saveFileWithCommonItemDialog(args));
  }

  static List<String>? _pickFilesWithCommonItemDialog(OpenSaveFileArgs args) {
    final hr = CoInitializeEx(
      COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE,
    );
    if (hr.isError) throw WindowsException(hr);

    try {
      return using((arena) {
        final dialog = arena.com<IFileOpenDialog>(FileOpenDialog);
        var options =
            dialog.getOptions() |
            FOS_FORCEFILESYSTEM |
            FOS_FILEMUSTEXIST |
            FOS_PATHMUSTEXIST |
            FOS_NOCHANGEDIR;
        if (args.allowMultiple) options |= FOS_ALLOWMULTISELECT;
        dialog.setOptions(FILEOPENDIALOGOPTIONS(options));
        _configureCommonItemDialog(dialog, args, arena);

        try {
          dialog.show(_ownerWindow(args));
        } on WindowsException catch (error) {
          if (error.hr == HRESULT_FROM_WIN32(ERROR_CANCELLED)) return null;
          rethrow;
        }

        if (!args.allowMultiple) {
          final result = dialog.getResult();
          if (result == null) return null;
          return [_shellItemPath(arena.adopt(result))];
        }

        final results = dialog.getResults();
        if (results == null) return null;
        final adoptedResults = arena.adopt(results);
        return [
          for (var index = 0; index < adoptedResults.getCount(); index++)
            if (adoptedResults.getItemAt(index) case final item?)
              _shellItemPath(arena.adopt(item)),
        ];
      });
    } finally {
      CoUninitialize();
    }
  }

  static String? _saveFileWithCommonItemDialog(OpenSaveFileArgs args) {
    final hr = CoInitializeEx(
      COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE,
    );
    if (hr.isError) throw WindowsException(hr);

    try {
      return using((arena) {
        final dialog = arena.com<IFileSaveDialog>(FileSaveDialog);
        var options =
            dialog.getOptions() |
            FOS_FORCEFILESYSTEM |
            FOS_PATHMUSTEXIST |
            FOS_NOCHANGEDIR;
        if (args.confirmOverwrite) options |= FOS_OVERWRITEPROMPT;
        dialog.setOptions(FILEOPENDIALOGOPTIONS(options));
        _configureCommonItemDialog(dialog, args, arena);
        if (args.defaultFileName case final fileName?) {
          FilePickerWindows().validateFileName(fileName);
          dialog.setFileName(arena.pcwstr(fileName));
          final defaultExtension = extension(fileName).replaceFirst('.', '');
          if (defaultExtension.isNotEmpty) {
            dialog.setDefaultExtension(arena.pcwstr(defaultExtension));
          }
        }

        try {
          dialog.show(_ownerWindow(args));
        } on WindowsException catch (error) {
          if (error.hr == HRESULT_FROM_WIN32(ERROR_CANCELLED)) return null;
          rethrow;
        }

        final result = dialog.getResult();
        return result == null ? null : _shellItemPath(arena.adopt(result));
      });
    } finally {
      CoUninitialize();
    }
  }

  static void _configureCommonItemDialog(
    IFileDialog dialog,
    OpenSaveFileArgs args,
    Arena arena,
  ) {
    dialog.setTitle(arena.pcwstr(args.dialogTitle ?? 'Select File'));
    if (args.initialDirectory case final initialDirectory?) {
      final folder = arena.adopt(
        SHCreateItemFromParsingName<IShellItem>(
          arena.pcwstr(initialDirectory),
          null,
        ),
      );
      dialog.setFolder(folder);
    }

    final filters = _filterSpecs(args.type, args.allowedExtensions);
    final nativeFilters = arena<COMDLG_FILTERSPEC>(filters.length);
    for (var index = 0; index < filters.length; index++) {
      nativeFilters[index]
        ..pszName = arena.pwstr(filters[index].$1)
        ..pszSpec = arena.pwstr(filters[index].$2);
    }
    dialog.setFileTypes(filters.length, nativeFilters);
    dialog.setFileTypeIndex(1);
  }

  static List<(String, String)> _filterSpecs(
    FileType type,
    List<String>? allowedExtensions,
  ) {
    if (type == FileType.custom &&
        (allowedExtensions == null || allowedExtensions.isEmpty)) {
      throw ArgumentError(
        'If type is set to FileType.custom, allowedExtensions cannot be null or empty.',
      );
    }
    return switch (type) {
      FileType.any => const [('All files', '*.*')],
      FileType.audio => const [
        ('Audio files', '*.aac;*.midi;*.mp3;*.ogg;*.wav;*.m4a'),
      ],
      FileType.custom => [
        ('Supported files', allowedExtensions!.map((e) => '*.$e').join(';')),
      ],
      FileType.image => const [
        ('Image files', '*.bmp;*.gif;*.jpeg;*.jpg;*.png;*.webp'),
      ],
      FileType.media => const [
        (
          'All media',
          '*.avi;*.flv;*.mkv;*.mov;*.mp4;*.mpeg;*.webm;*.wmv;*.bmp;*.gif;*.jpeg;*.jpg;*.png;*.webp',
        ),
      ],
      FileType.video => const [
        ('Video files', '*.avi;*.flv;*.mkv;*.mov;*.mp4;*.mpeg;*.webm;*.wmv'),
      ],
    };
  }

  static HWND? _ownerWindow(OpenSaveFileArgs args) {
    if (!args.lockParentWindow) return null;
    return args.parentWindowHandle != null
        ? Pointer.fromAddress(args.parentWindowHandle!) as HWND
        : GetForegroundWindow();
  }

  static String _shellItemPath(IShellItem item) {
    final path = item.getDisplayName(SIGDN_FILESYSPATH);
    try {
      return path.toDartString();
    } finally {
      CoTaskMemFree(path);
    }
  }
}
