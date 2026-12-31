import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:window_manager/window_manager.dart';

import '../../data/settings_repository.dart';
import '../../../../app/focus_sound.dart';
import '../../../../app/theme_controller.dart';
import '../../../../app/window_title_bar.dart';
import '../../../../core/account/account_service.dart';
import '../../../../core/config/app_config.dart';
import '../../../../features/auth/presentation/pages/sign_in_page.dart';
import '../../../account/presentation/pages/account_page.dart';
import '../../../history/data/history_repository.dart';
import '../../../../core/account/profile_service.dart';
import '../../../account/presentation/pages/friends_page.dart';
import '../../../account/presentation/pages/profile_picker_page.dart';
import '../../../account/presentation/widgets/profile_face.dart';
import '../../../account/presentation/widgets/set_password_dialog.dart';
import '../../../player/data/anime_language_store.dart';
import '../../../player/data/download_service.dart';
import '../../../player/data/offline_anime_cache.dart';
import '../../../player/presentation/pages/downloads_page.dart';
import '../../../history/presentation/pages/history_page.dart';
import '../../../radio/data/radio_service.dart';
import '../../../lists/presentation/pages/my_lists_page.dart';
import '../../../updates/data/update_checker.dart';
import '../../../updates/presentation/start_update.dart';
import '../../../../app/startup.dart';
import '../../../../shared/kaori_tips.dart';
import '../../../../shared/widgets/focusable_card.dart';
import '../../../../shared/widgets/kaori_icon.dart';
import '../../../../shared/widgets/kaori_image.dart';
import '../../../../shared/widgets/sao_labels.dart';
import '../../../../shared/widgets/sao_panel.dart';

/// Ajustes — recreated in the app's chamfered game-menu style:
/// panel rows with cut corners, square toggle switches and square color
/// swatches (no circles anywhere), Rajdhani headings + Inter body.
///
/// Sections: Cuenta y datos · Datos (exportar/importar) · Reproductor ·
/// Personalización · Ventana (Windows) · Anuncios · Actualizaciones ·
/// Versiones anteriores · Acerca de.
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _repo = SettingsRepository();
  final _history = HistoryRepository.instance;
  String _server = SettingsRepository.defaultServer;
  String _lang = SettingsRepository.defaultLang;
  String _aspectRatio = SettingsRepository.defaultAspectRatio;
  bool _autoPlayNext = true;
  int _waitMarginSecs = SettingsRepository.defaultWaitMarginSecs;
  int _waitButtonColor = SettingsRepository.defaultWaitButtonColor;
  // Master ads switch (single control for every ad placement).
  bool _adsBanner = true;
  String _windowTitle = SettingsRepository.defaultWindowTitle;

  StreamSubscription<AppUser?>? _authSub;
  bool _localExport = false;
  bool _askAnimeLanguage = true;
  bool _checkingUpdate = false;
  bool _updatePromptEnabled = true;
  List<UpdateInfo>? _allReleases;
  bool _releasesLoaded = false;

  @override
  void initState() {
    super.initState();
    _loadSettings();
    _loadUpdatePrefs();
    _loadReleases();
    _authSub = AccountService.instance.onAuthStateChanged.listen((_) {
      if (mounted) setState(() {});
    });
    AccountService.instance.localExportConsent().then((v) {
      if (mounted) setState(() => _localExport = v ?? false);
    });
    unawaited(DownloadService.instance.load());
  }

  @override
  void dispose() {
    _authSub?.cancel();
    super.dispose();
  }

  Future<void> _loadUpdatePrefs() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(
      () => _updatePromptEnabled =
          prefs.getBool(SettingsRepository.updatePromptDisabledKey) != true,
    );
  }

  Future<void> _loadReleases() async {
    final releases = await UpdateChecker().checkAll();
    if (!mounted) return;
    setState(() {
      _allReleases = releases;
      _releasesLoaded = true;
    });
  }

  Future<void> _loadSettings() async {
    await AnimeLanguageStore.instance.load();
    final results = await Future.wait([
      _repo.getPreferredServer(),
      _repo.getPreferredLanguage(),
      _repo.getAspectRatio(),
      _repo.getAutoPlayNext(),
      _repo.getAdBanner(),
      _repo.getAdInterstitial(),
      _repo.getWindowTitle(),
      _repo.getWaitMarginSecs(),
      _repo.getWaitButtonColor(),
    ]);
    if (mounted) {
      setState(() {
        _server = results[0] as String;
        _lang = results[1] as String;
        _aspectRatio = results[2] as String;
        _autoPlayNext = results[3] as bool;
        _adsBanner = (results[4] as bool) && (results[5] as bool);
        _windowTitle = results[6] as String;
        _waitMarginSecs = results[7] as int;
        _waitButtonColor = results[8] as int;
        _askAnimeLanguage = !AnimeLanguageStore.instance.dialogDismissed;
      });
    }
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// Edits the Windows window title and applies it immediately.
  Future<void> _editWindowTitle() async {
    final controller = TextEditingController(text: _windowTitle);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Título de la ventana'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 60,
          decoration: const InputDecoration(
            hintText: 'Kaori',
            labelText: 'Título',
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('Guardar'),
          ),
        ],
      ),
    );
    if (result == null || result.isEmpty || result == _windowTitle) return;
    setState(() => _windowTitle = result);
    await _repo.setWindowTitle(result);
    WindowTitleBar.titleNotifier.value = result;
    if (!kIsWeb && Platform.isWindows) {
      await windowManager.setTitle(result);
    }
  }

  // ---------------------------------------------------------------------------
  // Datos: exportar / importar respaldo completo
  // ---------------------------------------------------------------------------

  Directory _defaultExportDir() {
    if (!kIsWeb && Platform.isAndroid) {
      return Directory('/storage/emulated/0/Kaori/exportado');
    }
    final exeDir = File(Platform.resolvedExecutable).parent;
    return Directory('${exeDir.path}/Kaori/exportado');
  }

  Future<String?> _chooseFolderMode(String action) async {
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(action),
        content: Text(
          '¿Dónde $action?\n\n'
          'Predeterminado: ${_defaultExportDir().path}\n'
          'o elige otra carpeta con el explorador de archivos.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'choose'),
            child: const Text('Elegir carpeta'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'default'),
            child: const Text('Carpeta predeterminada'),
          ),
        ],
      ),
    );
  }

  Future<void> _exportData() async {
    final mode = await _chooseFolderMode('exportar tus datos');
    if (mode == null || !mounted) return;
    String? dirPath;
    if (mode == 'choose') {
      dirPath = await getDirectoryPath(confirmButtonText: 'Exportar aquí');
      if (dirPath == null || !mounted) return;
    }
    try {
      final service = AccountService.instance;
      await service.ensureListsLoadedForExport();
      await _history.ensureLoaded();
      final backup = {
        'app': 'Kaori',
        'version': 1,
        'exportedAt': DateTime.now().toIso8601String(),
        'lists': service.exportListsData(),
        'history': _history.entries.map((e) => e.toJson()).toList(),
        'settings': {
          'server': _server,
          'lang': _lang,
          'aspectRatio': _aspectRatio,
          'autoPlayNext': _autoPlayNext,
        },
      };
      final dir = Directory(dirPath ?? _defaultExportDir().path);
      await dir.create(recursive: true);
      final now = DateTime.now();
      String two(int v) => v.toString().padLeft(2, '0');
      final stamp =
          '${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}${two(now.second)}';
      final file = File('${dir.path}/kaori_backup_$stamp.json');
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert(backup),
      );
      _snack('Respaldo guardado en ${file.path}');
    } catch (e) {
      debugPrint('Kaori: export failed -> $e');
      await AccountService.instance.requestAllFilesAccessIfNeeded();
      _snack(
        'No se pudo exportar ahí. Si Android pidió permiso de archivos, '
        'jéntalo de nuevo tras concederlo.',
      );
    }
  }

  Future<void> _importData() async {
    final mode = await _chooseFolderMode('importar tus datos');
    if (mode == null || !mounted) return;
    String? dirPath;
    if (mode == 'choose') {
      dirPath = await getDirectoryPath(
        confirmButtonText: 'Buscar respaldos aquí',
      );
      if (dirPath == null || !mounted) return;
    }
    try {
      final dir = Directory(dirPath ?? _defaultExportDir().path);
      if (!await dir.exists()) {
        _snack(
          'No existe la carpeta ${dir.path}. Exporta primero un respaldo.',
        );
        return;
      }
      final files = await dir
          .list()
          .where((e) => e is File && e.path.endsWith('.json'))
          .cast<File>()
          .toList();
      files.sort(
        (a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()),
      );
      if (!mounted) return;
      if (files.isEmpty) {
        _snack('No se encontraron respaldos (.json) en esa carpeta.');
        return;
      }
      final picked = await showDialog<File>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Elige el respaldo a importar'),
          content: SizedBox(
            width: 420,
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final f in files)
                  ListTile(
                    leading: const KaoriIcon(KaoriIconKind.layers, size: 22),
                    title: Text(f.path.split(Platform.pathSeparator).last),
                    subtitle: Text('Modificado: ${f.lastModifiedSync()}'),
                    onTap: () => Navigator.pop(ctx, f),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancelar'),
            ),
          ],
        ),
      );
      if (picked == null || !mounted) return;
      final data =
          jsonDecode(await picked.readAsString()) as Map<String, dynamic>;
      final listsData = (data['lists'] as Map?)?.cast<String, dynamic>();
      final historyList = (data['history'] as List<dynamic>?) ?? [];
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Importar respaldo'),
          content: Text(
            'Se reemplazarán tus listas actuales por las del respaldo '
            '(${picked.path.split(Platform.pathSeparator).last}).\n\n'
            'Entradas de listas e historial del archivo: '
            '${historyList.length} de historial. '
            'Esta acción no se puede deshacer.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Importar'),
            ),
          ],
        ),
      );
      if (confirm != true || !mounted) return;
      final service = AccountService.instance;
      SyncReport? report;
      if (listsData != null) {
        report = await service.importListsData(listsData);
      }
      if (historyList.isNotEmpty) {
        await _history.replaceAll(
          historyList
              .map(
                (e) =>
                    HistoryEntry.fromJson((e as Map).cast<String, dynamic>()),
              )
              .toList(),
        );
      }
      final settings = (data['settings'] as Map?)?.cast<String, dynamic>();
      if (settings != null) {
        if (settings['server'] is String) {
          _server = settings['server'] as String;
          await _repo.setPreferredServer(_server);
        }
        if (settings['lang'] is String) {
          _lang = settings['lang'] as String;
          await _repo.setPreferredLanguage(_lang);
        }
        if (settings['aspectRatio'] is String) {
          _aspectRatio = settings['aspectRatio'] as String;
          await _repo.setAspectRatio(_aspectRatio);
        }
        if (settings['autoPlayNext'] is bool) {
          _autoPlayNext = settings['autoPlayNext'] as bool;
          await _repo.setAutoPlayNext(_autoPlayNext);
        }
        if (mounted) setState(() {});
      }
      if (!mounted) return;
      if (report != null && report.hasFailure) {
        _snack(
          'Importado, pero falló: ${report.failedBackends.join(', ')}. '
          'Tus datos quedaron en ${report.savedBackends.join(', ')} y se '
          'sincronizarán solos cuando vuelva la conexión.',
        );
      } else {
        _snack('Respaldo importado correctamente.');
      }
    } catch (e) {
      debugPrint('Kaori: import failed -> $e');
      _snack(
        'No se pudo importar ese archivo. Revisa que sea un respaldo de Kaori.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth >= 900) return _buildWideLayout();
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 900),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 32),
                children: _indexChildren(),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget Function()? _wideBuilder;

  List<Widget> _indexChildren() {
    return [
      const _PageTitle('AJUSTES'),
      const SizedBox(height: 14),
      _buildAccountHeader(),
      const SizedBox(height: 22),
      _SettingsRow(
        icon: KaoriIconKind.user,
        title: 'Cuenta y datos',
        subtitle: _accountIndexSubtitle(),
        onTap: () => _openSection('Cuenta y datos', _sectionCuenta),
      ),
      _SettingsRow(
        icon: KaoriIconKind.download,
        title: 'Datos',
        subtitle: 'Exportar e importar tus datos',
        onTap: () => _openSection('Datos', _sectionDatos),
      ),
      ListenableBuilder(
        listenable: DownloadService.instance,
        builder: (context, _) => _SettingsRow(
          icon: KaoriIconKind.download,
          title: 'Descargas',
          subtitle:
              '${DownloadService.instance.activeCount} en curso · '
              '${DownloadService.instance.completedCount} completadas',
          onTap: () {
            if (MediaQuery.sizeOf(context).width >= 900) {
              setState(() => _wideBuilder = () => const DownloadsPage());
            } else {
              Navigator.push(
                context,
                MaterialPageRoute<void>(builder: (_) => const DownloadsPage()),
              );
            }
          },
        ),
      ),
      _SettingsRow(
        icon: KaoriIconKind.screenPlay,
        title: 'Reproductor',
        subtitle: '$_server · ${_lang == 'SUB' ? 'Subtitulado' : 'Doblado'}',
        onTap: () => _openSection('Reproductor', _sectionReproductor),
      ),
      _SettingsRow(
        icon: KaoriIconKind.palette,
        title: 'Personalización',
        subtitle: switch (ThemeController.instance.themeMode) {
          AppThemeMode.system => 'Tema del sistema',
          AppThemeMode.light => 'Tema claro',
          AppThemeMode.dark => 'Tema oscuro',
        },
        onTap: () => _openSection('Personalización', _sectionPersonalizacion),
      ),
      if (FocusSound.supported)
        _SettingsRow(
          icon: KaoriIconKind.bell,
          title: 'Sonidos al navegar',
          subtitle: 'Blips al mover el foco · toca la fila para elegir estilo',
          onTap: () => _openSection('Personalización', _sectionPersonalizacion),
          trailing: _ChamferSwitch(
            value: ThemeController.instance.focusSounds,
            onChanged: (v) {
              setState(() {});
              ThemeController.instance.setFocusSounds(v);
            },
          ),
        ),
      _SettingsRow(
        icon: KaoriIconKind.radio,
        title: 'Radio japonesa',
        subtitle: 'Música de listen.moe — opcional, se activa en su sección',
        onTap: () => _openSection('Radio japonesa', _sectionRadio),
      ),
      if (!kIsWeb && Platform.isWindows)
        _SettingsRow(
          icon: KaoriIconKind.info,
          title: 'Ventana',
          subtitle: 'Título de la ventana y comportamiento',
          onTap: () => _openSection('Ventana', _sectionVentana),
        ),
      _SettingsRow(
        icon: KaoriIconKind.bell,
        title: 'Anuncios',
        subtitle: 'Próximamente',
        onTap: () => _openSection('Anuncios', _sectionAnuncios),
      ),
      _SettingsRow(
        icon: KaoriIconKind.download,
        title: 'Actualizaciones',
        subtitle: 'Versión ${AppConfig.appVersion} — buscar nuevas versiones',
        onTap: () => _openSection('Actualizaciones', _sectionActualizaciones),
      ),
      _SettingsRow(
        icon: KaoriIconKind.historyClock,
        title: 'Versiones anteriores',
        subtitle: 'Descargar una versión anterior',
        onTap: () => _openSection('Versiones anteriores', _sectionVersiones),
      ),
      _SettingsRow(
        icon: KaoriIconKind.sparkle,
        title: 'Ayuda y sugerencias',
        subtitle: 'Consejos, guía del reproductor y bienvenida',
        onTap: () => _openSection('Ayuda y sugerencias', _sectionAyuda),
      ),
      _SettingsRow(
        icon: KaoriIconKind.info,
        title: 'Acerca de',
        subtitle: 'Kaori v${AppConfig.appVersion}',
        onTap: () => _openSection('Acerca de', _sectionAcerca),
      ),
    ];
  }

  Widget _buildWideLayout() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: 340,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 20, 8, 32),
            children: _indexChildren(),
          ),
        ),
        const VerticalDivider(width: 1),
        Expanded(
          child: _wideBuilder == null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      KaoriIcon(
                        KaoriIconKind.sparkle,
                        size: 44,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'Selecciona una sección',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                )
              : AnimatedBuilder(
                  animation: _settingsVersion,
                  builder: (context, _) => _wideBuilder!(),
                ),
        ),
      ],
    );
  }

  final ValueNotifier<int> _settingsVersion = ValueNotifier<int>(0);

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _settingsVersion.value++;
  }

  void _openSection(String title, List<Widget> Function() buildChildren) {
    if (MediaQuery.sizeOf(context).width >= 900) {
      setState(() {
        _wideBuilder = () => ListView(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
          children: [
            _PageTitle(title.toUpperCase()),
            const SizedBox(height: 14),
            ...buildChildren(),
          ],
        );
      });
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => AnimatedBuilder(
          animation: _settingsVersion,
          builder: (context, _) =>
              _SettingsSectionPage(title: title, children: buildChildren()),
        ),
      ),
    ).then((_) {
      // Refresh index rows (profile photo/email) after coming back.
      if (mounted) setState(() {});
    });
  }

  /// Big centered account header at the top of the Ajustes index:
  /// large profile image, username, email, and the three quick
  /// options (Mis listas · Historial · Amigos) on one line.
  Widget _buildAccountHeader() {
    final service = AccountService.instance;
    final profiles = ProfileService.instance;
    final persona = profiles.loaded ? profiles.activeProfile : null;
    final separate = persona != null && profiles.activeIsSeparatePersona;
    final String name;
    final String emailLine;
    final Widget avatar;
    if (separate) {
      name = persona.name;
      emailLine = persona.isGuest
          ? 'Invitado · ${ProfileService.folderNameForId(persona.id)}'
          : (persona.linkedEmail ?? ProfileService.folderNameForId(persona.id));
      avatar = ProfileFaceAvatar(
        faceIndex: persona.faceIndex,
        photoUrl: persona.photoUrl,
        size: 110,
      );
    } else {
      name = service.currentUsername ?? 'Usuario';
      emailLine = service.currentUser?.email ?? 'Sin sesión iniciada';
      avatar = _buildAvatar(
        service.currentAvatarUrl,
        service.currentUsername,
        service.localAvatarPath,
        size: 110,
      );
    }

    Widget option(KaoriIconKind icon, String label, VoidCallback onTap) {
      return Expanded(
        child: ClipPath(
          clipper: const ChamferClipper(tr: 10, bl: 8),
          child: Material(
            color: Theme.of(
              context,
            ).colorScheme.surfaceContainerHighest.withValues(alpha: 0.55),
            child: InkWell(
              onTap: onTap,
              child: Container(
                height: 66,
                alignment: Alignment.center,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    KaoriIcon(
                      icon,
                      size: 22,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(height: 5),
                    Text(
                      label,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    void push(Widget page) {
      // Wide two-pane layout: load into the right pane like the
      // other sections; narrow screens keep route navigation.
      if (MediaQuery.sizeOf(context).width >= 900) {
        setState(() => _wideBuilder = () => page);
        return;
      }
      Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));
    }

    return Column(
      children: [
        InkWell(
          onTap: () => _openSection('Cuenta y datos', _sectionCuenta),
          child: Column(
            children: [
              Center(child: avatar),
              const SizedBox(height: 12),
              Text(
                name,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontFamily: 'Rajdhani',
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                emailLine,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            children: [
              option(KaoriIconKind.bookmark, 'Mis listas', () {
                push(const MyListsPage());
              }),
              const SizedBox(width: 10),
              option(KaoriIconKind.historyClock, 'Historial', () {
                push(const HistoryPage());
              }),
              const SizedBox(width: 10),
              option(KaoriIconKind.people, 'Amigos', () {
                push(const FriendsPage());
              }),
            ],
          ),
        ),
      ],
    );
  }

  /// Index subtitle for the account row: a separate persona (guest
  /// or another account) never shows the signed-in session's email.
  String _accountIndexSubtitle() {
    final profiles = ProfileService.instance;
    final persona = profiles.loaded ? profiles.activeProfile : null;
    if (persona != null && profiles.activeIsSeparatePersona) {
      return persona.isGuest
          ? 'Invitado · ${ProfileService.folderNameForId(persona.id)}'
          : (persona.linkedEmail ?? ProfileService.folderNameForId(persona.id));
    }
    return AccountService.instance.currentUser?.email ??
        'Iniciar sesión / Registrarse';
  }

  Future<void> _showStartupProfileDialog() async {
    final svc = ProfileService.instance;
    await svc.load();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Perfil al abrir la app'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            RadioListTile<String?>(
              title: const Text('Preguntar quién está viendo'),
              subtitle: const Text('Elegir perfil en cada inicio'),
              value: null,
              groupValue: svc.defaultProfileId,
              onChanged: (v) async {
                await svc.setDefaultProfile(null);
                if (ctx.mounted) Navigator.pop(ctx);
              },
            ),
            for (final p in svc.profiles)
              RadioListTile<String?>(
                title: Text('Siempre ${p.name}'),
                subtitle: Text(
                  p.isGuest
                      ? 'Invitado · ${ProfileService.folderNameForId(p.id)}'
                      : ProfileService.folderNameForId(p.id),
                ),
                value: p.id,
                groupValue: svc.defaultProfileId,
                onChanged: (v) async {
                  await svc.setDefaultProfile(v);
                  if (ctx.mounted) Navigator.pop(ctx);
                },
              ),
          ],
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  List<Widget> _sectionCuenta() => [
    _buildAccountSection(),
    _SettingsRow(
      icon: KaoriIconKind.people,
      title: 'Amigos',
      subtitle: 'Busca por nombre de usuario y agrega amigos',
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => const FriendsPage()),
        );
      },
    ),
    if (AccountService.instance.needsPassword)
      _SettingsRow(
        icon: KaoriIconKind.checkCircle,
        title: 'Agregar contraseña',
        subtitle:
            'Tu cuenta entró con Google: protégela con una contraseña '
            'para poder entrar también con tu correo',
        onTap: () => unawaited(showSetPasswordDialog(context, forced: false)),
      ),
    _SettingsRow(
      icon: KaoriIconKind.user,
      title: 'Perfil al abrir la app',
      subtitle: () {
        final svc = ProfileService.instance;
        final defId = svc.defaultProfileId;
        final def = defId == null ? null : svc.byId(defId);
        return def == null
            ? 'Preguntar quién está viendo en cada inicio'
            : 'Iniciar siempre con ${def.name} (${ProfileService.folderNameForId(def.id)})';
      }(),
      onTap: _showStartupProfileDialog,
    ),
    _SettingsRow(
      icon: KaoriIconKind.bookmark,
      title: 'Mis listas',
      subtitle: 'Favoritos, deseados y vistos (en tu cuenta)',
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => const MyListsPage()),
        );
      },
    ),
    _SettingsRow(
      icon: KaoriIconKind.historyClock,
      title: 'Historial',
      subtitle: 'Animes y episodios que has visto',
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const HistoryPage()),
        );
      },
    ),
    _SettingsRow(
      icon: KaoriIconKind.layers,
      title: 'Copia local de tus listas',
      subtitle:
          '${AccountService.localListsPathLabel()}\nFavoritos.json · Vistos.json · Deseados.json',
      trailing: _ChamferSwitch(
        value: _localExport,
        onChanged: (v) async {
          setState(() => _localExport = v);
          await AccountService.instance.setLocalExportConsent(v);
        },
      ),
    ),
    const _SettingsRow(
      icon: KaoriIconKind.info,
      title: 'Comandos de chat de sala',
      subtitle: 'Escríbelos en el chat de una sala; no se envían como mensaje.',
    ),
    const _SettingsRow(
      icon: KaoriIconKind.sparkle,
      title: '/seranfitrión',
      subtitle:
          'Te convierte en anfitrión de la sala; el anfitrión actual cede el puesto.',
    ),
    const _SettingsRow(
      icon: KaoriIconKind.sparkle,
      title: '/reset',
      subtitle:
          'Apaga y enciende la cámara del otro dispositivo para refrescar su video.',
    ),
    const _SettingsRow(
      icon: KaoriIconKind.sparkle,
      title: '/forzarTraer',
      subtitle: 'Obliga al otro a venir al episodio que estás viendo.',
    ),
    const _SettingsRow(
      icon: KaoriIconKind.sparkle,
      title: '/audio <segundos>',
      subtitle:
          'Mueve el audio del otro dispositivo ±60s (ej. /audio 2 lo retrasa 2s; /audio -1 lo adelanta 1s).',
    ),
    const _SettingsRow(
      icon: KaoriIconKind.sparkle,
      title: '/comandos',
      subtitle: 'Muestra esta lista de comandos en el chat de la sala.',
    ),
  ];

  List<Widget> _sectionDatos() => [
    _SettingsRow(
      icon: KaoriIconKind.download,
      title: 'Exportar datos',
      subtitle:
          'Copia de seguridad de tus listas e historial en un archivo .json',
      onTap: _exportData,
    ),
    _SettingsRow(
      icon: KaoriIconKind.upload,
      title: 'Importar datos',
      subtitle:
          'Restaura un respaldo exportado (predeterminado o el que elijas)',
      onTap: _importData,
    ),
  ];

  List<Widget> _sectionReproductor() => [
    _SettingsRow(
      icon: KaoriIconKind.server,
      title: 'Servidor predeterminado',
      subtitle: _server,
      onTap: _showServerPicker,
    ),
    _SettingsRow(
      icon: KaoriIconKind.globe,
      title: 'Idioma predeterminado',
      subtitle: _lang == 'SUB' ? 'Subtitulado' : 'Doblado',
      onTap: _showLangPicker,
    ),
    _SettingsRow(
      icon: KaoriIconKind.expand,
      title: 'Relación de aspecto',
      subtitle: _aspectRatio == SettingsRepository.aspectRatioFill
          ? 'Estirar para llenar la pantalla'
          : 'Original (según el video)',
      onTap: _showAspectRatioPicker,
    ),
    _SettingsRow(
      icon: KaoriIconKind.sparkle,
      title: 'Reproducción automática',
      subtitle: 'Reproducir el siguiente episodio al terminar',
      trailing: _ChamferSwitch(
        value: _autoPlayNext,
        onChanged: (v) async {
          setState(() => _autoPlayNext = v);
          await _repo.setAutoPlayNext(v);
        },
      ),
    ),
    _SettingsRow(
      icon: KaoriIconKind.clock,
      title: 'Margen para esperar en sala',
      subtitle:
          '$_waitMarginSecs segundos de diferencia antes del botón Esperar',
      onTap: _showWaitMarginPicker,
    ),
    _SettingsRow(
      icon: KaoriIconKind.palette,
      title: 'Color del botón Esperar',
      subtitle: 'Color en los controles del reproductor',
      trailing: Container(
        width: 26,
        height: 26,
        color: Color(_waitButtonColor),
      ),
      onTap: _showWaitColorPicker,
    ),
  ];

  List<Widget> _sectionPersonalizacion() => [
    _buildThemeSection(),
    _buildBackgroundSection(),
  ];

  List<Widget> _sectionVentana() => [
    _SettingsRow(
      icon: KaoriIconKind.info,
      title: 'Título de la ventana',
      subtitle: 'Se muestra en la barra de título (ahora: "$_windowTitle")',
      onTap: _editWindowTitle,
    ),
  ];

  List<Widget> _sectionAnuncios() => [
    const _SettingsRow(
      icon: KaoriIconKind.bell,
      title: 'Anuncios',
      subtitle: 'Próximamente. Kaori no muestra publicidad por ahora.',
    ),
    _SettingsRow(
      icon: KaoriIconKind.screenPlay,
      title: 'Anuncios',
      subtitle: 'Próximamente',
      trailing: Opacity(
        opacity: 0.45,
        child: _ChamferSwitch(value: false, onChanged: (_) {}),
      ),
    ),
  ];

  /// Explains that ads support the project and asks before turning
  /// them off. Returns true only when the user taps "Aceptar";
  /// "Cancelar" and "Apoyar" both keep ads enabled.
  Future<bool> _confirmDisableAds() async {
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Desactivar anuncios'),
        content: const Text(
          'Los anuncios son el apoyo que mantiene Kaori gratuito: '
          'con ellos se paga el servidor y el desarrollo del proyecto.\n\n'
          'Si los desactivas, desaparecen la tira, los anuncios del '
          'carrusel y los que aparecen entre episodios y animes.\n\n'
          '¿Seguro que quieres desactivarlos?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'cancel'),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'support'),
            child: const Text('Apoyar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'accept'),
            child: const Text('Aceptar'),
          ),
        ],
      ),
    );
    return result == 'accept';
  }

  List<Widget> _sectionActualizaciones() => [
    _SettingsRow(
      icon: KaoriIconKind.download,
      title: 'Buscar actualizaciones',
      subtitle:
          'Versión ${AppConfig.appVersion} — busca nuevas versiones en GitHub',
      trailing: _checkingUpdate
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : null,
      onTap: _checkingUpdate ? null : _checkForUpdate,
    ),
    _SettingsRow(
      icon: KaoriIconKind.list,
      title: 'Ver registro de cambios',
      subtitle: 'Notas de la última versión publicada en GitHub',
      onTap: _showChangelog,
    ),
    ValueListenableBuilder<double?>(
      valueListenable: updateDownloadProgress,
      builder: (context, p, _) {
        if (p == null) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Descargando actualización… ${(p * 100).round()}%',
                style: const TextStyle(fontSize: 12.5),
              ),
              const SizedBox(height: 6),
              LinearProgressIndicator(value: p),
            ],
          ),
        );
      },
    ),
    ValueListenableBuilder<String?>(
      valueListenable: updateDownloadedFile,
      builder: (context, path, _) {
        if (path == null) return const SizedBox.shrink();
        return _SettingsRow(
          icon: KaoriIconKind.download,
          title: 'Instalar actualización descargada',
          subtitle: 'El archivo ya está en este equipo — abre el instalador',
          onTap: () => installDownloaded(context),
        );
      },
    ),
    _SettingsRow(
      icon: KaoriIconKind.bell,
      title: 'Preguntar al iniciar',
      subtitle:
          'Avisar al abrir la app cuando hay una versión nueva (desactívelo si elegiste "No volver a recordar")',
      trailing: _ChamferSwitch(
        value: _updatePromptEnabled,
        onChanged: (v) async {
          setState(() => _updatePromptEnabled = v);
          final prefs = await SharedPreferences.getInstance();
          await prefs.setBool(SettingsRepository.updatePromptDisabledKey, !v);
        },
      ),
    ),
  ];

  List<Widget> _sectionVersiones() => [
    if (!kIsWeb && Platform.isAndroid)
      const _SettingsRow(
        icon: KaoriIconKind.info,
        title: 'Nota para Android',
        subtitle:
            'El APK descargado se guarda en Descargas. Si no lo tienes ahí, descárgalo de nuevo desde esta lista. Para instalar una versión anterior a la actual, desinstala primero la versión instalada.',
      ),
    if (!_releasesLoaded)
      const Padding(
        padding: EdgeInsets.all(24),
        child: Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      )
    else if (_allReleases == null || _allReleases!.isEmpty)
      const _SettingsRow(
        icon: KaoriIconKind.historyClock,
        title: 'No hay versiones publicadas',
        subtitle: 'Las versiones aparecerán aquí cuando publiques en GitHub',
      )
    else
      for (final release in _allReleases!) _buildReleaseTile(release),
  ];

  /// Reads every essential tip (same list as the welcome wizard).
  void _showTipsDialog() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sugerencias de Kaori'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < kaoriTips.length; i++) ...[
                  if (i > 0) const SizedBox(height: 10),
                  KaoriTipCard(tip: kaoriTips[i]),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cerrar'),
          ),
        ],
      ),
    );
  }

  /// Re-runs the first-launch welcome wizard (preferences, tips, login).
  Future<void> _restartWelcome() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(SettingsRepository.onboardingDoneKey, false);
    if (!mounted) return;
    final outerContext = context;
    await Navigator.push<void>(
      outerContext,
      MaterialPageRoute<void>(
        builder: (ctx) => WelcomeWizardPage(
          onFinished: () async {
            final p = await SharedPreferences.getInstance();
            await p.setBool(SettingsRepository.onboardingDoneKey, true);
            final active = ProfileService.instance.activeProfile;
            if (active != null && !active.welcomeSeen) {
              active.welcomeSeen = true;
              await ProfileService.instance.updateProfile(active);
            }
            if (ctx.mounted) Navigator.pop(ctx);
          },
        ),
      ),
    );
  }

  /// Lists this account's remembered per-anime languages: remove a
  /// mistaken one, or reset everything so the dialog asks again.
  Future<void> _showAnimeLanguagePresets() async {
    final store = AnimeLanguageStore.instance;
    await store.load();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          final entries = store.animes.entries.toList()
            ..sort((a, b) => a.key.compareTo(b.key));
          String pretty(String slug) => slug
              .split('-')
              .map(
                (w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}',
              )
              .join(' ');
          return AlertDialog(
            title: const Text('Idioma por anime'),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    store.globalLang == null
                        ? 'Esta cuenta no tiene idioma global para animes con doblaje.'
                        : 'Idioma global para animes con doblaje: '
                              '${store.globalLang == 'DUB' ? 'Español latino' : 'Japonés subtitulado'}',
                    style: const TextStyle(fontSize: 13),
                  ),
                  const SizedBox(height: 10),
                  if (entries.isEmpty)
                    const Text('Ningún anime con idioma guardado todavía.')
                  else
                    Flexible(
                      child: ListView(
                        shrinkWrap: true,
                        children: [
                          for (final e in entries)
                            ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: Text(pretty(e.key)),
                              subtitle: Text(
                                e.value == 'DUB'
                                    ? 'Español latino'
                                    : 'Japonés subtitulado',
                              ),
                              trailing: IconButton(
                                tooltip: 'Quitar',
                                icon: const Icon(
                                  Icons.delete_outline,
                                  size: 20,
                                ),
                                onPressed: () async {
                                  await store.removeAnime(e.key);
                                  setS(() {});
                                },
                              ),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cerrar'),
              ),
              FilledButton(
                onPressed: () async {
                  await store.clearAllPresets();
                  if (ctx.mounted) Navigator.pop(ctx);
                  _snack(
                    'Idiomas olvidados en esta cuenta: se volverá a '
                    'preguntar la próxima vez.',
                  );
                },
                child: const Text('Reiniciar todo'),
              ),
            ],
          );
        },
      ),
    );
    if (mounted) setState(() {});
  }

  List<Widget> _sectionAyuda() => [
    _SettingsRow(
      icon: KaoriIconKind.layers,
      title: 'Idiomas guardados por anime',
      subtitle:
          'Quita un anime elegido por error o reinícialo todo (solo esta cuenta)',
      onTap: _showAnimeLanguagePresets,
    ),
    _SettingsRow(
      icon: KaoriIconKind.sparkle,
      title: 'Ver sugerencias',
      subtitle: 'Los consejos esenciales de Kaori, cuando los necesites',
      onTap: _showTipsDialog,
    ),
    _SettingsRow(
      icon: KaoriIconKind.refresh,
      title: 'Reiniciar bienvenida',
      subtitle: 'Volver a configurar la app con el asistente de bienvenida',
      onTap: _restartWelcome,
    ),
    _SettingsRow(
      icon: KaoriIconKind.layers,
      title: 'Preguntar idioma por anime',
      subtitle:
          'Al entrar a un anime con doblaje, preguntar Subtitulado/Doblado y recordarlo (se guarda en kaori_anime_languages.json)',
      trailing: _ChamferSwitch(
        value: _askAnimeLanguage,
        onChanged: (v) async {
          setState(() => _askAnimeLanguage = v);
          await AnimeLanguageStore.instance.setDialogDismissed(!v);
        },
      ),
    ),
    _SettingsRow(
      icon: KaoriIconKind.screenPlay,
      title: 'Reiniciar guía del reproductor',
      subtitle:
          'La guía de opciones volverá a aparecer la próxima vez que reproduzcas un episodio',
      onTap: () async {
        await SettingsRepository().setPlayerTutorialDone(false);
        _snack(
          'Listo: la guía del reproductor aparecerá en tu próxima reproducción.',
        );
      },
    ),
  ];

  List<Widget> _sectionAcerca() => [
    _SettingsRow(
      icon: KaoriIconKind.info,
      title: 'Acerca de Kaori',
      subtitle: 'Kaori v${AppConfig.appVersion}',
      onTap: () {
        showAboutDialog(
          context: context,
          applicationName: 'Kaori',
          applicationVersion: AppConfig.appVersion,
          children: [const Text('App de anime usando datos de AnimeAV1.')],
        );
      },
    ),
  ];

  ReleaseAsset? _assetForPlatform(UpdateInfo release) {
    if (kIsWeb) return null;
    if (Platform.isWindows) return release.assetFor('.exe');
    return release.assetFor('.apk');
  }

  Widget _buildReleaseTile(UpdateInfo release) {
    final asset = _assetForPlatform(release);
    final date = release.publishedAt;
    final dateText = date == null
        ? ''
        : '${date.day.toString().padLeft(2, '0')}/'
              '${date.month.toString().padLeft(2, '0')}/${date.year}';
    return _SettingsRow(
      icon: KaoriIconKind.historyClock,
      title: 'Kaori v${release.version}',
      subtitle: [
        if (dateText.isNotEmpty) dateText,
        if (release.title != null && release.title!.isNotEmpty) release.title!,
      ].join(' — '),
      trailing: asset == null
          ? const KaoriIcon(KaoriIconKind.error, size: 20, color: Colors.grey)
          : IconButton(
              icon: const KaoriIcon(KaoriIconKind.download, size: 20),
              tooltip: 'Descargar esta versión',
              onPressed: () => _downloadRelease(asset, release.version),
            ),
      onTap: asset == null
          ? null
          : () => _downloadRelease(asset, release.version),
    );
  }

  Future<void> _downloadRelease(ReleaseAsset asset, String version) async {
    if (!mounted) return;
    await startUpdate(context, asset, version: version);
  }

  Widget _buildThemeSection() {
    final c = ThemeController.instance;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SettingsRow(
          icon: KaoriIconKind.brightness,
          title: 'Tema',
          subtitle: switch (c.themeMode) {
            AppThemeMode.system => 'Como el sistema',
            AppThemeMode.light => 'Claro',
            AppThemeMode.dark => 'Oscuro',
          },
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
          child: _ChamferSegmented<AppThemeMode>(
            value: c.themeMode,
            options: const [
              (AppThemeMode.system, 'Sistema'),
              (AppThemeMode.light, 'Claro'),
              (AppThemeMode.dark, 'Oscuro'),
            ],
            onChanged: c.setThemeMode,
          ),
        ),
        const _SettingsRow(
          icon: KaoriIconKind.palette,
          title: 'Color de énfasis',
          subtitle: 'Se aplica a botones, barras y resaltados',
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
          child: _colorPicker(
            choices: ThemeController.accentChoices,
            selected: c.accent,
            onPick: c.setAccent,
          ),
        ),
      ],
    );
  }

  List<Widget> _sectionRadio() => [
    ListenableBuilder(
      listenable: RadioService.instance,
      builder: (context, _) => _SettingsRow(
        icon: KaoriIconKind.radio,
        title: 'Radio japonesa (listen.moe)',
        subtitle: RadioService.instance.enabled
            ? 'Suena en segundo plano · se pausa al ver un episodio'
            : 'Música japonesa mientras usas Kaori, con datos en vivo',
        trailing: _ChamferSwitch(
          value: RadioService.instance.enabled,
          onChanged: RadioService.instance.setEnabled,
        ),
      ),
    ),
    const _RadioNowCard(),
  ];

  Widget _buildBackgroundSection() {
    final c = ThemeController.instance;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SettingsRow(
          icon: KaoriIconKind.sparkle,
          title: 'Fondo decorativo',
          subtitle: switch (c.bgPattern) {
            BgPattern.waves => 'Neón suave (estático, sin gasto de batería)',
            BgPattern.rain => 'Cuadrícula SAO (estático, sin gasto de batería)',
            BgPattern.sakura => 'Pétalos de sakura (estático)',
            BgPattern.stars => 'Campo de estrellas (estático)',
            BgPattern.bubbles => 'Burbujas (estático)',
          },
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
          child: _ChamferSegmented<BgPattern>(
            value: c.bgPattern,
            options: const [
              (BgPattern.waves, 'Neón suave'),
              (BgPattern.rain, 'Cuadrícula SAO'),
              (BgPattern.sakura, 'Sakura'),
              (BgPattern.stars, 'Estrellas'),
              (BgPattern.bubbles, 'Burbujas'),
            ],
            onChanged: c.setBgPattern,
          ),
        ),
        _SettingsRow(
          icon: KaoriIconKind.sparkle,
          title: 'Animaciones de fondo',
          subtitle: 'Solo en Sakura y Estrellas',
          trailing: _ChamferSwitch(
            value: c.bgAnimations,
            onChanged: (v) {
              setState(() {});
              c.setBgAnimations(v);
            },
          ),
        ),
        if (FocusSound.supported) ...[
          _SettingsRow(
            icon: KaoriIconKind.bell,
            title: 'Sonidos al navegar',
            subtitle:
                'Blips breves al mover el foco con el control o las teclas (apagados por defecto)',
            trailing: _ChamferSwitch(
              value: ThemeController.instance.focusSounds,
              onChanged: (v) {
                setState(() {});
                ThemeController.instance.setFocusSounds(v);
              },
            ),
          ),
          const _SettingsRow(
            icon: KaoriIconKind.bell,
            title: 'Estilo de sonido',
            subtitle:
                'Timbres para los blips de navegación (se escucha una muestra al elegir)',
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
            child: _ChamferSegmented<int>(
              value: c.focusSoundStyle,
              options: const [
                (0, 'Clásico'),
                (1, 'Burbuja'),
                (2, 'Olas'),
                (3, 'Ping'),
              ],
              onChanged: (v) {
                setState(() {});
                c.setFocusSoundStyle(v);
                // Preview only makes sense with sounds on.
                if (c.focusSounds) unawaited(FocusSound.preview());
              },
            ),
          ),
        ],
        const _SettingsRow(
          icon: KaoriIconKind.palette,
          title: 'Colores del fondo',
          subtitle: 'Colores A y B que usa el patrón',
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
          child: _colorPicker(
            choices: ThemeController.waveChoices,
            selected: c.bgColorA,
            onPick: c.setBgColorA,
            label: 'Color A',
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
          child: _colorPicker(
            choices: ThemeController.waveChoices,
            selected: c.bgColorB,
            onPick: c.setBgColorB,
            label: 'Color B',
          ),
        ),
      ],
    );
  }

  /// Square chamfer swatches (no round color balls).
  Widget _colorPicker({
    required List<Color> choices,
    required Color selected,
    required ValueChanged<Color> onPick,
    String? label,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (label != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final color in choices)
              FocusableCard(
                chamfer: 7,
                onTap: () => onPick(color),
                child: Container(
                  width: 34,
                  height: 34,
                  color: color,
                  alignment: Alignment.center,
                  child: color.toARGB32() == selected.toARGB32()
                      ? const KaoriIcon(
                          KaoriIconKind.check,
                          size: 18,
                          color: Colors.white,
                        )
                      : null,
                ),
              ),
          ],
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Actualizaciones
  // ---------------------------------------------------------------------------

  Future<void> _checkForUpdate() async {
    setState(() => _checkingUpdate = true);
    try {
      final update = await UpdateChecker().checkLatest();
      if (!mounted) return;
      if (update == null) {
        await _showMessage(
          'No se pudo comprobar actualizaciones',
          'Revisa tu conexión e inténtalo de nuevo.',
        );
        return;
      }
      if (!update.isNewerThan(AppConfig.appVersion)) {
        await _showMessage(
          'Ya tienes la última versión',
          'Kaori v${AppConfig.appVersion} está actualizado. Fuente: '
              '${AppConfig.githubReleasePage}',
        );
        return;
      }
      await _showUpdateDialog(update);
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  Future<void> _showUpdateDialog(UpdateInfo update) async {
    final isWindows = !kIsWeb && Platform.isWindows;
    final isAndroid = !kIsWeb && Platform.isAndroid;
    final windowsAsset = update.assetFor('.exe');
    final androidAsset = update.assetFor('.apk');
    final ready = downloadedForVersion(update.version);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Nueva versión disponible'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Kaori ${update.title ?? update.version} '
                '(tienes v${AppConfig.appVersion})',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              Text(
                ready
                    ? 'Esta versión ya está descargada en este equipo.'
                    : 'El registro de cambios está en Ajustes → '
                          'Actualizaciones → Ver registro de cambios.',
              ),
              const SizedBox(height: 16),
              if (isAndroid && androidAsset != null)
                FilledButton.icon(
                  onPressed: () {
                    Navigator.pop(ctx);
                    if (ready) {
                      installDownloaded(context);
                    } else {
                      _download(androidAsset, update.version);
                    }
                  },
                  icon: const KaoriIcon(KaoriIconKind.download, size: 18),
                  label: Text(
                    ready
                        ? 'Instalar actualización descargada'
                        : 'Descargar APK (${_mb(androidAsset.sizeBytes)})',
                  ),
                ),
              if (isWindows && windowsAsset != null)
                FilledButton.icon(
                  onPressed: () {
                    Navigator.pop(ctx);
                    if (ready) {
                      installDownloaded(context);
                    } else {
                      _download(windowsAsset, update.version);
                    }
                  },
                  icon: const KaoriIcon(KaoriIconKind.screenPlay, size: 18),
                  label: Text(
                    ready
                        ? 'Instalar actualización descargada'
                        : 'Descargar e instalar (${_mb(windowsAsset.sizeBytes)})',
                  ),
                ),
              if ((!isAndroid && !isWindows) ||
                  (androidAsset == null && windowsAsset == null))
                TextButton.icon(
                  onPressed: () => launchUrl(
                    Uri.parse(AppConfig.githubReleasePage),
                    mode: LaunchMode.externalApplication,
                  ),
                  icon: const KaoriIcon(KaoriIconKind.upload, size: 18),
                  label: const Text('Ver la versión en GitHub'),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cerrar'),
          ),
        ],
      ),
    );
  }

  /// Release notes live only here (Ajustes → Actualizaciones): the
  /// update dialogs stay short and never dump the full changelog.
  Future<void> _showChangelog() async {
    var release = _allReleases?.isNotEmpty == true ? _allReleases!.first : null;
    release ??= await UpdateChecker().checkLatest();
    if (!mounted) return;
    final notes = release?.notes?.trim();
    if (release == null || notes == null || notes.isEmpty) {
      await _showMessage(
        'Registro de cambios',
        'Todavía no hay notas publicadas para esta versión. '
            'Revisa tu conexión e inténtalo de nuevo.',
      );
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Registro de cambios · v${release!.version}'),
        content: SizedBox(
          width: 400,
          child: SingleChildScrollView(child: Text(notes)),
        ),
        actions: [
          TextButton(
            onPressed: () => launchUrl(
              Uri.parse(AppConfig.githubReleasePage),
              mode: LaunchMode.externalApplication,
            ),
            child: const Text('Ver en GitHub'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cerrar'),
          ),
        ],
      ),
    );
  }

  Future<void> _download(ReleaseAsset asset, String version) async {
    if (!mounted) return;
    await startUpdate(context, asset, version: version);
  }

  String _mb(int bytes) =>
      bytes > 0 ? '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB' : '?';

  Future<void> _showMessage(String title, String body) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cerrar'),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Cuenta
  // ---------------------------------------------------------------------------

  /// Opens the Netflix-style picker standalone (Ajustes → Cambiar de
  /// cuenta): selecting a persona switches lists/history to it.
  Future<void> _openProfilePickerStandalone() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (ctx) => ProfilePickerPage(
          onSelected: (id) async {
            await ProfileService.instance.setActive(id);
            await AccountService.instance.reloadListsForActiveProfile();
            await HistoryRepository.instance.reloadForActiveProfile();
            await _repo.reloadForActiveProfile();
            await AnimeLanguageStore.instance.reloadForActiveProfile();
            await DownloadService.instance.reloadForActiveProfile();
            await OfflineAnimeCache.instance.reloadForActiveProfile();
            if (ctx.mounted) Navigator.pop(ctx);
          },
        ),
      ),
    );
    if (!mounted) return;
    // A brand-new profile gets its own welcome the first time it's
    // selected (same rule as at app start).
    final p = ProfileService.instance.activeProfile;
    if (p != null && !p.welcomeSeen) {
      await Navigator.push<void>(
        context,
        MaterialPageRoute<void>(
          builder: (_) => WelcomeWizardPage(
            onFinished: () async {
              p.welcomeSeen = true;
              await ProfileService.instance.updateProfile(p);
              final prefs = await SharedPreferences.getInstance();
              await prefs.setBool(SettingsRepository.onboardingDoneKey, true);
              if (mounted) setState(() {});
            },
          ),
        ),
      );
    }
    if (mounted) setState(() {});
  }

  Widget _buildAccountSection() {
    final service = AccountService.instance;
    final user = service.currentUser;
    // Guest/separate persona: show THIS profile (its face and its
    // Cuenta(<id>)), never the signed-in account hiding behind it.
    final profiles = ProfileService.instance;
    final persona = profiles.loaded ? profiles.activeProfile : null;
    final separate = persona != null && profiles.activeIsSeparatePersona;
    if (separate) {
      return Column(
        children: [
          _SettingsRow(
            icon: KaoriIconKind.user,
            title: persona.name,
            subtitle: persona.isGuest
                ? 'Invitado · ${ProfileService.folderNameForId(persona.id)} — inicia sesión para respaldar en la nube'
                : ProfileService.folderNameForId(persona.id),
            leadingAvatar: ProfileFaceAvatar(
              faceIndex: persona.faceIndex,
              photoUrl: persona.photoUrl,
              size: 44,
            ),
            onTap: _openProfilePickerStandalone,
          ),
          _SettingsRow(
            icon: KaoriIconKind.people,
            title: 'Cambiar de cuenta',
            subtitle: 'Ahora: ${ProfileService.folderNameForId(persona.id)}',
            onTap: _openProfilePickerStandalone,
          ),
          _SettingsRow(
            icon: KaoriIconKind.user,
            title: 'Cuenta y datos',
            subtitle: user == null
                ? 'Iniciar sesión / Registrarse'
                : 'Nombre, imagen, contraseña y cerrar sesión',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) =>
                    user == null ? const SignInPage() : const AccountPage(),
              ),
            ),
          ),
        ],
      );
    }
    if (user == null) {
      return Column(
        children: [
          _SettingsRow(
            icon: KaoriIconKind.login,
            title: 'Iniciar sesión / Registrarse',
            subtitle:
                'Guarda tus listas en la nube (favoritos, deseados, vistos)',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute<void>(builder: (_) => const SignInPage()),
            ),
          ),
          _SettingsRow(
            icon: KaoriIconKind.people,
            title: 'Cambiar de cuenta',
            subtitle: 'Elegir otro perfil de este dispositivo',
            onTap: _openProfilePickerStandalone,
          ),
        ],
      );
    }
    return Column(
      children: [
        _SettingsRow(
          icon: KaoriIconKind.people,
          title: 'Cambiar de cuenta',
          subtitle: persona == null
              ? 'Elegir otro perfil de este dispositivo'
              : 'Ahora: ${ProfileService.folderNameForId(persona.id)}',
          onTap: _openProfilePickerStandalone,
        ),
        _SettingsRow(
          icon: KaoriIconKind.user,
          title: 'Cuenta y datos',
          subtitle: 'Nombre, imagen, contraseña y cerrar sesión',
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute<void>(builder: (_) => const AccountPage()),
          ),
        ),
        _SettingsRow(
          icon: KaoriIconKind.image,
          title: 'Imagen por URL',
          subtitle:
              service.avatarUrlOverride ??
              'Sin URL personalizada (se guarda en tu cuenta)',
          onTap: _showAvatarUrlDialog,
        ),
        _SettingsRow(
          icon: KaoriIconKind.image,
          title: 'Imagen del equipo',
          subtitle: service.localAvatarPath != null
              ? 'Foto local — solo en este equipo'
              : 'Elegir una foto (no se sube a ningún servidor)',
          onTap: _pickLocalAvatar,
        ),
        if (service.localAvatarPath != null ||
            service.avatarUrlOverride != null)
          _SettingsRow(
            icon: KaoriIconKind.trash,
            title: 'Quitar imagen personalizada',
            subtitle: 'Vuelve a la foto de Google o a tu inicial',
            onTap: () async {
              await service.setAvatarUrl(null);
              await service.clearLocalAvatar();
              if (mounted) setState(() {});
            },
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () async {
                await service.signOut();
                if (mounted) setState(() {});
              },
              child: const Text('Cerrar sesión'),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildAvatar(
    String? url,
    String? username,
    String? localPath, {
    double size = 44,
  }) {
    // Separate persona (guest/other account): its colored face, not
    // the signed-in account's photo/initial.
    final profiles = ProfileService.instance;
    final persona = profiles.loaded ? profiles.activeProfile : null;
    if (persona != null && profiles.activeIsSeparatePersona) {
      return ClipPath(
        clipper: const ChamferClipper(tr: 8, bl: 7),
        child: ProfileFaceAvatar(
          faceIndex: persona.faceIndex,
          photoUrl: persona.photoUrl,
          size: size,
          animate: size > 60,
        ),
      );
    }
    final letter = (username ?? '?').substring(0, 1).toUpperCase();
    final fallback = ClipPath(
      clipper: const ChamferClipper(tr: 8, bl: 7),
      child: Container(
        width: size,
        height: size,
        color: Theme.of(context).colorScheme.primaryContainer,
        alignment: Alignment.center,
        child: Text(
          letter,
          style: TextStyle(fontSize: size * 0.45, fontWeight: FontWeight.bold),
        ),
      ),
    );
    // Local photo wins on THIS device (never uploaded).
    if (localPath != null && localPath.isNotEmpty) {
      final file = File(localPath);
      if (file.existsSync()) {
        return ClipPath(
          clipper: const ChamferClipper(tr: 8, bl: 7),
          child: SizedBox(
            width: size,
            height: size,
            child: Image.file(
              file,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => fallback,
            ),
          ),
        );
      }
    }
    if (url == null || url.isEmpty) return fallback;
    return ClipPath(
      clipper: const ChamferClipper(tr: 8, bl: 7),
      child: SizedBox(
        width: size,
        height: size,
        child: KaoriImage(url: url, placeholderIcon: KaoriIconKind.user),
      ),
    );
  }

  Future<void> _showAvatarUrlDialog() async {
    final service = AccountService.instance;
    final controller = TextEditingController(
      text: service.avatarUrlOverride ?? '',
    );
    final url = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Imagen por URL'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Pega la URL de una imagen. Se guarda solo la URL en tu '
              'cuenta (Supabase) y se muestra en salas y en tu perfil.',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              decoration: const InputDecoration(
                hintText: 'https://…/tu-foto.png',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, ''),
            child: const Text('Quitar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: const Text('Guardar'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (url == null || !mounted) return;
    await service.setAvatarUrl(url.isEmpty ? null : url);
    if (mounted) {
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            url.isEmpty
                ? 'Imagen por URL eliminada'
                : 'URL guardada en tu cuenta',
          ),
        ),
      );
    }
  }

  Future<void> _pickLocalAvatar() async {
    final service = AccountService.instance;
    try {
      final picked = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'image',
            extensions: ['png', 'jpg', 'jpeg', 'webp', 'gif'],
          ),
        ],
      );
      if (picked == null) return;
      await service.setLocalAvatarFromFile(picked.path);
      if (mounted) {
        setState(() {});
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Foto local guardada (solo en este equipo)'),
          ),
        );
      }
    } catch (e) {
      debugPrint('Kaori: pick avatar failed -> $e');
    }
  }

  // ---------------------------------------------------------------------------
  // Reproductor pickers
  // ---------------------------------------------------------------------------

  void _showWaitMarginPicker() {
    showDialog(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Margen para esperar'),
        children: SettingsRepository.waitMarginOptions.map((secs) {
          final selected = _waitMarginSecs == secs;
          return SimpleDialogOption(
            onPressed: () async {
              await _repo.setWaitMarginSecs(secs);
              setState(() => _waitMarginSecs = secs);
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: Row(
              children: [
                KaoriIcon(
                  selected ? KaoriIconKind.checkCircle : KaoriIconKind.square,
                  size: 20,
                  color: selected
                      ? Theme.of(context).colorScheme.primary
                      : null,
                ),
                const SizedBox(width: 12),
                Text('$secs segundos'),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }

  void _showWaitColorPicker() {
    const options = <(String, int)>[
      ('Ámbar', 0xFFFFB300),
      ('Cyan', 0xFF00E5FF),
      ('Lima', 0xFFB6FF00),
      ('Rosa', 0xFFFF5C8A),
      ('Violeta', 0xFF9D7BFF),
    ];
    showDialog(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Color del botón Esperar'),
        children: options.map((o) {
          final selected = _waitButtonColor == o.$2;
          return SimpleDialogOption(
            onPressed: () async {
              await _repo.setWaitButtonColor(o.$2);
              setState(() => _waitButtonColor = o.$2);
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: Row(
              children: [
                Container(width: 22, height: 22, color: Color(o.$2)),
                const SizedBox(width: 12),
                Text(o.$1),
                const Spacer(),
                if (selected)
                  const KaoriIcon(KaoriIconKind.checkCircle, size: 20),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }

  void _showServerPicker() {
    showDialog(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Servidor predeterminado'),
        children: SettingsRepository.availableServers.map((s) {
          final selected = _server == s;
          return SimpleDialogOption(
            onPressed: () async {
              await _repo.setPreferredServer(s);
              setState(() => _server = s);
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: Row(
              children: [
                KaoriIcon(
                  selected ? KaoriIconKind.checkCircle : KaoriIconKind.square,
                  size: 20,
                  color: selected
                      ? Theme.of(context).colorScheme.primary
                      : null,
                ),
                const SizedBox(width: 12),
                Text(s),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }

  void _showAspectRatioPicker() {
    showDialog(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Relación de aspecto'),
        children: [
          SimpleDialogOption(
            onPressed: () async {
              await _repo.setAspectRatio(SettingsRepository.aspectRatioFill);
              setState(() => _aspectRatio = SettingsRepository.aspectRatioFill);
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: Row(
              children: [
                KaoriIcon(
                  _aspectRatio == SettingsRepository.aspectRatioFill
                      ? KaoriIconKind.checkCircle
                      : KaoriIconKind.square,
                  size: 20,
                  color: _aspectRatio == SettingsRepository.aspectRatioFill
                      ? Theme.of(context).colorScheme.primary
                      : null,
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Estirar para llenar la pantalla'),
                      Text(
                        'Llena todo el dispositivo (por defecto)',
                        style: TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          SimpleDialogOption(
            onPressed: () async {
              await _repo.setAspectRatio(
                SettingsRepository.aspectRatioOriginal,
              );
              setState(
                () => _aspectRatio = SettingsRepository.aspectRatioOriginal,
              );
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: Row(
              children: [
                KaoriIcon(
                  _aspectRatio == SettingsRepository.aspectRatioOriginal
                      ? KaoriIconKind.checkCircle
                      : KaoriIconKind.square,
                  size: 20,
                  color: _aspectRatio == SettingsRepository.aspectRatioOriginal
                      ? Theme.of(context).colorScheme.primary
                      : null,
                ),
                const SizedBox(width: 12),
                const Text('Original (según el video)'),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _showLangPicker() {
    showDialog(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Idioma predeterminado'),
        children: SettingsRepository.availableLanguages.map((l) {
          final selected = _lang == l;
          return SimpleDialogOption(
            onPressed: () async {
              await _repo.setPreferredLanguage(l);
              setState(() => _lang = l);
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: Row(
              children: [
                KaoriIcon(
                  selected ? KaoriIconKind.checkCircle : KaoriIconKind.square,
                  size: 20,
                  color: selected
                      ? Theme.of(context).colorScheme.primary
                      : null,
                ),
                const SizedBox(width: 12),
                Text(l == 'SUB' ? 'Subtitulado (SUB)' : 'Doblado (DUB)'),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// New settings components (chamfered game-menu style)
// ---------------------------------------------------------------------------

class _PageTitle extends StatelessWidget {
  final String title;

  const _PageTitle(this.title);

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(width: 5, height: 30, color: SaoColors.cyan),
        const SizedBox(width: 10),
        Text(
          title,
          style: const TextStyle(
            fontFamily: 'Rajdhani',
            fontSize: 28,
            fontWeight: FontWeight.w700,
            letterSpacing: 2,
          ),
        ),
      ],
    );
  }
}

/// One settings row: chamfered panel, cyan left accent, custom icon.
/// Live "now playing" card for the listen.moe radio section: cover art,
/// song, artists, album/source, listeners, who requested it, track
/// progress and the previous songs. Ticks every second so the progress
/// bar follows the track start time reported by the gateway.
class _RadioNowCard extends StatefulWidget {
  const _RadioNowCard();

  @override
  State<_RadioNowCard> createState() => _RadioNowCardState();
}

class _RadioNowCardState extends State<_RadioNowCard> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      final now = RadioService.instance.nowPlaying;
      if (mounted && now != null && now.durationSecs > 0) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  String _fmt(Duration d) {
    final m = d.inMinutes;
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final radio = RadioService.instance;
    return ListenableBuilder(
      listenable: radio,
      builder: (context, _) {
        if (!radio.enabled) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: Text(
              'Actívala para escuchar música japonesa mientras navegas. '
              'Verás la canción, el artista y la carátula en vivo, y la '
              'radio se pausa sola cuando reproduces un episodio.',
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
            ),
          );
        }
        final now = radio.nowPlaying;
        return Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
          child: Container(
            decoration: BoxDecoration(
              color: dark ? const Color(0xFF0D1428) : Colors.white,
              border: Border(left: BorderSide(color: SaoColors.cyan, width: 2)),
            ),
            padding: const EdgeInsets.all(14),
            child: now == null
                ? const Row(
                    children: [
                      SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      SizedBox(width: 12),
                      Text('Conectando con listen.moe…'),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ClipPath(
                            clipper: const ChamferClipper(tr: 10, bl: 8),
                            child: KaoriImage(
                              url: now.albumImageUrl,
                              fallbackUrl: now.artistImageUrl,
                              width: 84,
                              height: 84,
                              placeholderIcon: KaoriIconKind.radio,
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'SONANDO AHORA · LISTEN.MOE',
                                  style: TextStyle(
                                    fontFamily: 'Rajdhani',
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 1.2,
                                    color: scheme.primary,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  now.title.isEmpty ? '…' : now.title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontFamily: 'Rajdhani',
                                    fontSize: 20,
                                    fontWeight: FontWeight.w700,
                                    color: dark
                                        ? Colors.white
                                        : scheme.onSurface,
                                  ),
                                ),
                                if (now.titleRomaji != null &&
                                    now.titleRomaji != now.title)
                                  Text(
                                    now.titleRomaji!,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                if (now.artistsLabel.isNotEmpty)
                                  Text(
                                    now.artistsLabel,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: scheme.primary,
                                    ),
                                  ),
                                if (now.albumName != null)
                                  Text(
                                    'Álbum: ${now.albumName}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                if (now.sourceLabel != null)
                                  Text(
                                    'De: ${now.sourceLabel}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 16,
                        runSpacing: 4,
                        children: [
                          if (now.listeners > 0)
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                KaoriIcon(
                                  KaoriIconKind.people,
                                  size: 16,
                                  color: scheme.onSurfaceVariant,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  '${now.listeners} oyentes',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          if (now.requester != null)
                            Text(
                              'Pedida por ${now.requester}',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          if (now.eventName != null)
                            Text(
                              now.eventName!,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                      if (now.durationSecs > 0) ...[
                        const SizedBox(height: 10),
                        LinearProgressIndicator(
                          value: (now.elapsed.inSeconds / now.durationSecs)
                              .clamp(0.0, 1.0),
                        ),
                        const SizedBox(height: 4),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              _fmt(now.elapsed),
                              style: TextStyle(
                                fontSize: 12,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            Text(
                              _fmt(Duration(seconds: now.durationSecs)),
                              style: TextStyle(
                                fontSize: 12,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          FilledButton.icon(
                            onPressed: radio.togglePlay,
                            icon: KaoriIcon(
                              radio.playing
                                  ? KaoriIconKind.square
                                  : KaoriIconKind.play,
                              size: 16,
                            ),
                            label: Text(radio.playing ? 'Pausar' : 'Escuchar'),
                          ),
                          const Spacer(),
                          TextButton.icon(
                            onPressed: () => launchUrl(
                              Uri.parse(RadioService.siteUrl),
                              mode: LaunchMode.externalApplication,
                            ),
                            icon: const KaoriIcon(
                              KaoriIconKind.globe,
                              size: 16,
                            ),
                            label: const Text('listen.moe'),
                          ),
                        ],
                      ),
                      Row(
                        children: [
                          Text(
                            'Volumen',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          Expanded(
                            child: Slider(
                              value: radio.volume,
                              onChanged: radio.setVolume,
                            ),
                          ),
                          Text(
                            '${(radio.volume * 100).round()}%',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                      if (now.lastPlayed.isNotEmpty) ...[
                        const Divider(height: 20),
                        Text(
                          'ÚLTIMAS CANCIONES',
                          style: TextStyle(
                            fontFamily: 'Rajdhani',
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 1.2,
                            color: scheme.primary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        for (final track in now.lastPlayed.take(4))
                          Padding(
                            padding: const EdgeInsets.only(bottom: 3),
                            child: Text(
                              track.artistsLabel.isEmpty
                                  ? track.title
                                  : '${track.title} — ${track.artistsLabel}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                      ],
                    ],
                  ),
          ),
        );
      },
    );
  }
}

class _SettingsRow extends StatelessWidget {
  final KaoriIconKind icon;
  final String title;
  final String subtitle;
  final Widget? trailing;
  final Widget? leadingAvatar;
  final VoidCallback? onTap;

  const _SettingsRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.trailing,
    this.leadingAvatar,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: FocusableCard(
        chamfer: 10,
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            // Theme-adaptive card: navy in dark, white in light (the
            // fixed navy card made onSurfaceVariant subtitles muddy
            // olive-gray illegible in light theme).
            color: dark ? const Color(0xFF0D1428) : Colors.white,
            border: const Border(
              left: BorderSide(color: SaoColors.cyan, width: 2),
            ),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              leadingAvatar ?? KaoriIcon(icon, size: 24, color: scheme.primary),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontFamily: 'Rajdhani',
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: dark ? Colors.white : scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (onTap != null && trailing == null)
                KaoriIcon(
                  KaoriIconKind.chevronRight,
                  size: 20,
                  color: scheme.onSurfaceVariant,
                )
              else if (trailing != null)
                trailing!,
            ],
          ),
        ),
      ),
    );
  }
}

/// Square chamfer toggle switch (no round Material switch).
class _ChamferSwitch extends StatelessWidget {
  final bool value;
  final ValueChanged<bool> onChanged;

  const _ChamferSwitch({required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return FocusableCard(
      chamfer: 6,
      onTap: () => onChanged(!value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        width: 48,
        height: 26,
        color: value
            ? SaoColors.cyan.withValues(alpha: 0.35)
            : const Color(0xFF1A2338),
        child: Stack(
          children: [
            AnimatedPositioned(
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOutCubic,
              left: value ? 26 : 4,
              top: 4,
              width: 18,
              height: 18,
              child: ClipPath(
                clipper: const ChamferClipper(tr: 5, bl: 4),
                child: Container(
                  color: value ? SaoColors.cyan : Colors.white54,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Segmented selector with chamfered buttons.
class _ChamferSegmented<T> extends StatelessWidget {
  final T value;
  final List<(T, String)> options;
  final ValueChanged<T> onChanged;

  const _ChamferSegmented({
    required this.value,
    required this.options,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        for (var i = 0; i < options.length; i++) ...[
          if (i > 0) const SizedBox(width: 6),
          Expanded(
            child: FocusableCard(
              chamfer: 8,
              onTap: () => onChanged(options[i].$1),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                padding: const EdgeInsets.symmetric(vertical: 9),
                color: options[i].$1 == value
                    ? SaoColors.cyan
                    : const Color(0xFF131B33),
                alignment: Alignment.center,
                child: Text(
                  options[i].$2,
                  style: TextStyle(
                    fontFamily: 'Rajdhani',
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                    color: options[i].$1 == value
                        ? const Color(0xFF00222B)
                        : Colors.white70,
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// One settings section as its own page (index -> section).
class _SettingsSectionPage extends StatelessWidget {
  final String title;
  final List<Widget> children;

  const _SettingsSectionPage({required this.title, required this.children});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 32),
            children: children,
          ),
        ),
      ),
    );
  }
}
