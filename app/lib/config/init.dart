import 'dart:async';
import 'package:dart_mappable/dart_mappable.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';
import 'package:localsend_app/config/refena.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/provider/animation_provider.dart';
import 'package:localsend_app/provider/app_arguments_provider.dart';
import 'package:localsend_app/provider/device_info_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/network/webrtc/signaling_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
// [FOSS_REMOVE_START]
import 'package:localsend_app/provider/purchase_provider.dart';
// [FOSS_REMOVE_END]
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:localsend_app/provider/window_dimensions_provider.dart';
import 'package:localsend_app/relay/relay.dart';
import 'package:localsend_app/relay/routes.dart';
import 'package:localsend_app/util/i18n.dart';
import 'package:localsend_app/util/native/autostart_helper.dart';
import 'package:localsend_app/util/native/cache_helper.dart';
import 'package:localsend_app/util/native/channel/android_channel.dart';
import 'package:localsend_app/util/native/context_menu_helper.dart';
import 'package:localsend_app/util/native/device_info_helper.dart';
import 'package:localsend_app/util/native/exit_helper.dart';
import 'package:localsend_app/util/native/macos_channel.dart';
import 'package:localsend_app/util/native/platform_check.dart';
import 'package:localsend_app/util/native/tray_helper.dart';
import 'package:localsend_app/util/notification_strings.dart';
import 'package:localsend_app/util/ui/dynamic_colors.dart';
import 'package:localsend_app/util/ui/snackbar.dart';
import 'package:localsend_app/widget/dialogs/local_network_dialog.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/model/dto/file_dto.dart';
import 'package:localsend_isolates/model/dto/multicast_dto.dart';
import 'package:localsend_isolates/rust/api/logging.dart' as rust_logging;
import 'package:localsend_isolates/util/foreground_service.dart';
import 'package:localsend_isolates/util/logger.dart';
import 'package:localsend_isolates/util/rust_init.dart';
import 'package:localsend_isolates/util/show_instance.dart';
import 'package:localsend_isolates/util/transfer_notification.dart';
import 'package:logging/logging.dart';
import 'package:marionette_flutter/marionette_flutter.dart';
import 'package:refena_flutter/addons.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:routerino/routerino.dart';
import 'package:share_handler/share_handler.dart';
import 'package:window_manager/window_manager.dart';

final _logger = Logger('Init');

/// Will be called before the MaterialApp started
Future<RefenaContainer> preInit(List<String> args) async {
  if (kDebugMode) {
    // Lets the Marionette MCP server drive the app (tap, scroll, screenshot).
    MarionetteBinding.ensureInitialized();
  } else {
    WidgetsFlutterBinding.ensureInitialized();
  }

  if (defaultTargetPlatform == TargetPlatform.macOS && args.isEmpty) {
    final launchArgs = await const MethodChannel('main-delegate-channel').invokeListMethod<String>('launchArguments') ?? [];
    if (launchArgs.firstOrNull == startHiddenFlag || ShareAction.parse(launchArgs.firstOrNull) != null) args = launchArgs;
  }

  initLogger(args.contains('-v') || args.contains('--verbose') ? Level.ALL : Level.INFO);

  if (checkPlatform([TargetPlatform.linux])) {
    try {
      cacheWaylandStatus(await isWaylandDisplay());
    } catch (e) {
      _logger.warning('Reading display backend failed; using session type: $e');
    }
  }

  MapperContainer.globals.use(const FileDtoMapper());

  await initRustLib();

  if (kDebugMode) {
    try {
      await rust_logging.enableDebugLogging();
    } catch (e) {
      _logger.warning('Enabling debug logging failed', e);
    }
  }

  final dynamicColors = await getDynamicColors();

  final persistenceService = await PersistenceService.initialize(
    supportsDynamicColors: dynamicColors != null,
  );

  if (persistenceService.isFirstAppStart && !persistenceService.isPortableMode()) {
    await enableContextMenu();
  }

  await initI18n();

  TransferNotification.init(notificationStrings);

  bool startHidden = false;
  if (checkPlatformIsDesktop()) {
    // Check if this app is already open and let it "show up".
    // If this is the case, then exit the current instance.

    final handedOver = await notifyRunningInstance(
      securityContext: persistenceService.getSecurityContext(),
      port: persistenceService.getPort(),
      https: persistenceService.isHttps(),
      showToken: persistenceService.getShowToken(),
      args: args,
      connectionTimeout: const Duration(seconds: 2),
      responseTimeout: const Duration(seconds: 2),
    );
    if (handedOver) {
      _logger.info('Forwarded ${args.length} launch arguments to the running instance.');
      await exitApp(); // Another instance does exist
    }

    // initialize tray AFTER i18n has been initialized
    try {
      await initTray();
    } catch (e) {
      _logger.warning('Initializing tray failed: $e');
    }

    // initialize size and position
    await WindowManager.instance.ensureInitialized();
    if (checkPlatformIsNotWaylandDesktop()) {
      await windowManager.setAlwaysOnTop(persistenceService.getAlwaysOnTop());
    }
    await WindowDimensionsController(persistenceService).initDimensionsConfiguration();
    if (args.contains(startHiddenFlag) || ShareAction.parse(args.firstOrNull) != null) {
      // keep this app hidden
      startHidden = true;
    } else if (defaultTargetPlatform == TargetPlatform.macOS) {
      startHidden = await isLaunchedAsLoginItem() && await getLaunchAtLoginMinimized();
    }

    if (startHidden) {
      unawaited(hideToTray(initializing: true));
    } else {
      unawaited(showFromTray(initializing: true));
    }

    if (defaultTargetPlatform == TargetPlatform.macOS) {
      await setupStatusBar();
    }
  }

  setDefaultRouteTransition();

  final container = RefenaContainer(
    observers: kDebugMode ? [CustomRefenaObserver()] : [],
    overrides: [
      persistenceProvider.overrideWithValue(persistenceService),
      deviceRawInfoProvider.overrideWithValue(await getDeviceInfo()),
      appArgumentsProvider.overrideWithValue(args),
      tvProvider.overrideWithValue(await checkIfTv()),
      dynamicColorsProvider.overrideWithValue(dynamicColors),
      sleepProvider.overrideWithInitialState((ref) => startHidden),
    ],
    platformHint: RefenaScope.getPlatformHint(), // help Refena know the correct platform
  );

  // compatibility for Routerino. TODO: Remove Routerino
  Routerino.navigatorKey = container.read(navigationProvider).key;

  // initialize multi-threading
  await container.set(
    parentIsolateProvider.overrideWithNotifier((ref) {
      final settings = ref.read(settingsProvider);
      return IsolateController(
        initialState: ParentIsolateState.initial(
          SyncState(
            rootIsolateToken: RootIsolateToken.instance!,
            securityContext: persistenceService.getSecurityContext(),
            deviceInfo: ref.read(deviceInfoProvider),
            alias: settings.alias,
            port: settings.port,
            networkWhitelist: settings.networkWhitelist,
            networkBlacklist: settings.networkBlacklist,
            protocol: settings.https ? ProtocolType.https : ProtocolType.http,
            multicastGroup: settings.multicastGroup,
            discoveryTimeout: settings.discoveryTimeout,
            serverRunning: defaultTargetPlatform != TargetPlatform.android,
            download: false,
          ),
        ),
      );
    }),
  );

  await container.redux(parentIsolateProvider).dispatchAsync(IsolateSetupAction());

  if (defaultTargetPlatform == TargetPlatform.macOS) {
    container.stream(statusBarProgressProvider).map((event) => event.next).distinct().listen((percent) async {
      try {
        await updateStatusBarProgress(percent);
      } catch (e) {
        _logger.warning('Updating menu bar progress failed', e);
      }
    });
  }

  return container;
}

StreamSubscription? _sharedMediaSubscription;

/// Will be called when home page has been initialized
Future<void> postInit(BuildContext context, Ref ref, bool appStart) async {
  await updateSystemOverlayStyle(context);

  if (checkPlatform([TargetPlatform.android])) {
    // On some TVs, requesting a high refresh rate can trigger HDMI resync and blank the display when entering or leaving the app.
    // https://github.com/localsend/localsend/issues/3452
    if (!ref.read(tvProvider)) {
      try {
        await FlutterDisplayMode.setHighRefreshRate();
      } catch (e) {
        _logger.warning('Setting high refresh rate failed', e);
      }
    }

    // Android 17+ blocks multicast discovery and LAN connections until this permission is granted,
    // so ask before the server and discovery start.
    final localNetworkGranted = await requestLocalNetworkPermissionAndroid();
    if (!localNetworkGranted) {
      _logger.warning('Local network permission denied. Discovery and transfers may not work.');
      if (context.mounted) {
        await context.pushBottomSheet(() => const LocalNetworkDialog());
      }
    }
  }

  try {
    final relay = ref.notifier(relayProvider);
    if (defaultTargetPlatform == TargetPlatform.android) {
      if (appStart) ForegroundService.onCancelTransfers(relay.cancelTransfers);
      await relay.receive(true);
    } else {
      await relay.receive(true);
    }
  } catch (e) {
    if (context.mounted) {
      context.showSnackBar(e.toString());
    }
  }

  try {
    ref.redux(nearbyDevicesProvider).dispatchAsync(StartDiscoveryListener()); // ignore: unawaited_futures
  } catch (e) {
    _logger.warning('Starting discovery listener failed', e);
  }

  // ignore: dead_code
  if (webRTCEnabled) {
    ref.redux(signalingProvider).dispatch(SetupSignalingConnection());
  }

  if (appStart) {
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      // handle dropped files
      pendingFilesStream.listen((files) async {
        try {
          await ref.global.dispatchAsync(HandleAppStartArgumentsAction(args: files));
        } finally {
          await const MethodChannel('main-delegate-channel').invokeMethod<void>('releaseFiles', files);
        }
      });

      await setupMethodCallHandler();
    }
    if (defaultTargetPlatform != TargetPlatform.android) {
      final args = ref.read(appArgumentsProvider);
      await ref.global.dispatchAsync(
        HandleAppStartArgumentsAction(
          args: args,
        ),
      );
    }
  }

  bool hasInitialShare = false;

  if (defaultTargetPlatform != TargetPlatform.android && checkPlatformCanReceiveShareIntent()) {
    final shareHandler = ShareHandlerPlatform.instance;

    if (appStart) {
      final initialSharedPayload = await shareHandler.getInitialSharedMedia();
      if (initialSharedPayload != null) {
        hasInitialShare = true;
        // ignore: unawaited_futures
        ref.global.dispatchAsync(
          HandleAppStartArgumentsAction(
            media: initialSharedPayload,
          ),
        );
      }
    }

    _sharedMediaSubscription?.cancel(); // ignore: unawaited_futures
    _sharedMediaSubscription = shareHandler.sharedMediaStream.listen((SharedMedia payload) async {
      await ref.global.dispatchAsync(
        HandleAppStartArgumentsAction(
          media: payload,
        ),
      );
    });
  }

  if (appStart && !hasInitialShare && (checkPlatformWithGallery() || checkPlatformCanReceiveShareIntent())) {
    // Clear cache on every app start.
    // If we received a share intent, then don't clear it, otherwise the shared file will be lost.
    ref.global.dispatchAsync(ClearCacheAction()); // ignore: unawaited_futures
  }

  // [FOSS_REMOVE_START]
  if (checkPlatformSupportPayment()) {
    // ignore: unawaited_futures
    ref.redux(purchaseProvider).dispatchAsync(InitPurchaseStream());
  }
  // [FOSS_REMOVE_END]
}

// A cold share starts the transfer engine without mounting a window or opening a receiver.
Future<bool> attachAndroid(Ref ref, VoidCallback show) async {
  var mounted = false;
  final relay = ref.notifier(relayProvider);
  nativeRelay.setMethodCallHandler((call) async {
    switch (call.method) {
      case 'cameraStatus':
        relay.cameraStatus.value = call.arguments as String?;
      case 'cameraNetworkChanged':
        relay.cameraNetworkChanged();
      case 'cameraResume':
        final args = call.arguments as List;
        if (args[0] == ref.read(relayProvider).camera) relay.window.restore(args[1] as int, args[2] as int, relay.now());
      case 'photo':
        relay.photo(call.arguments as List);
      case 'share':
        await ref.global.dispatchAsync(HandleAppStartArgumentsAction(args: (call.arguments as List).cast<String>()));
      case 'pause':
        relay.pause ??= Completer<void>();
      case 'resume':
        relay.resume();
      case 'cancel':
        relay.cancelSending();
      case 'stop':
        await relay.receive(false);
      case 'open':
        if (!mounted) {
          mounted = true;
          show();
        } else {
          await relay.receive(true);
        }
    }
  });
  mounted = await nativeRelay.invokeMethod<bool>('ready') == true;
  relay.monitor();
  return mounted;
}
