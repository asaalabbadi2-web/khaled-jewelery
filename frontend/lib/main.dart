import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'dart:async';
import 'dart:ui';
import 'package:flutter/services.dart';
import 'src/url_strategy_stub.dart'
    if (dart.library.html) 'src/url_strategy_web.dart'
    as url_strategy;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:provider/provider.dart';
import 'providers/settings_provider.dart';
import 'providers/quick_actions_provider.dart';
import 'providers/auth_provider.dart';
import 'providers/sales_race_refresh_provider.dart';
import 'services/scale/scale_service.dart';
import 'app_route_observer.dart';
import 'theme/app_theme.dart'; // 🆕 نظام الثيم الموحد
import 'screens/home_screen_enhanced.dart';
import 'screens/add_item_screen_enhanced.dart';
import 'api_service.dart';
import 'screens/login_screen.dart';
import 'screens/change_password_screen.dart';
import 'screens/initial_setup_screen.dart';
import 'screens/server_address_screen.dart';
import 'screens/items_or_pieces_screen.dart';
import 'widgets/archive_banner.dart';
import 'widgets/app_update_banner.dart';
import 'widgets/server_address_banner.dart';
import 'src/ios_web_text_fields_platform.dart';
import 'src/pointer_end_guard_platform.dart';
import 'services/reader_broadcast.dart';
import 'services/app_update.dart';
import 'services/server_address.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Make Flutter web use clean paths like /setup instead of /#/setup.
  // Set web URL strategy only when running on web.
  url_strategy.setPathUrlStrategy();

  // The iPhone's browser dropped the end of a touch while its own text tools ran over a field -- the
  // screen held where it was pulled, a field deaf, two selections and two magnifiers (ADR-108): its text
  // fields are Flutter's alone, and a touch whose end is lost all the same is ended by the guard. Once,
  // before the app; the web only.
  await settleIosWebTextFields();
  installPointerEndGuard();
  // The reader app (Android): the reader's broadcasts, as its device settings say (stage م1).
  await ReaderBroadcast.instance.load();
  // The reader app on production (م4أ): the server's address set on this device, the one that answers.
  await ServerAddress.instance.load();

  final authProvider = AuthProvider();
  // nothing set yet: the gate asks for the address first, and signs in after it (no server to ask now)
  if (ServerAddress.instance.configured) await authProvider.init();

  // معالجة الأخطاء التي يلتقطها Flutter
  FlutterError.onError = (FlutterErrorDetails details) {
    FlutterError.presentError(details);
    if (kDebugMode) {
      // في وضع التطوير، اطبع الخطأ للتشخيص
      debugPrint('🔴 Flutter Error: ${details.exception}');
      debugPrint('Stack trace: ${details.stack}');
    }
  };

  // معالجة الأخطاء التي لا يلتقطها Flutter (مثل async errors)
  PlatformDispatcher.instance.onError = (error, stack) {
    if (kDebugMode) {
      debugPrint('🔴 Uncaught Error: $error');
      debugPrint('Stack trace: $stack');
    }
    return true; // يشير إلى أن الخطأ تم معالجته
  };

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthProvider>.value(value: authProvider),
        ChangeNotifierProvider(
          create: (context) {
            final provider = SettingsProvider();
            final auth = context.read<AuthProvider>();
            provider.loadSettings(
              // Every signed-in user reads the settings (main karat, VAT…);
              // only changing them is system.settings (ADR-036).
              fetchRemote: auth.isAuthenticated,
            );
            // and again on each sign-in: a device signed in after it opened
            // sold with the defaults (VAT charged; the owner, 23 Nov 2026)
            provider.followSignIn(auth, () => auth.isAuthenticated);
            return provider;
          },
        ),
        ChangeNotifierProvider(
          create: (context) => ThemeProvider(), // 🆕 مزود الثيم
        ),
        ChangeNotifierProvider(
          create: (context) =>
              QuickActionsProvider(), // 🆕 مزود الأزرار السريعة
        ),
        ChangeNotifierProvider(
          create: (context) => SalesRaceRefreshProvider(),
        ),
        // One scale for the whole app (ADR-106): the station and a scrap line read the same one.
        ChangeNotifierProvider(create: (_) => ScaleService()),
      ],
      child: const MyApp(),
    ),
  );

}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> with WidgetsBindingObserver {
  Locale _locale = const Locale('ar');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Back in the app: which of the server's addresses answers now (م4أ) -- the internet may have come or gone.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ServerAddress.instance.check();
      AppUpdate.instance.check(); // a release uploaded meanwhile (ADR-112 م4ب)
    }
  }

  void _toggleLocale() {
    setState(() {
      _locale = _locale.languageCode == 'ar'
          ? const Locale('en')
          : const Locale('ar');
    });
  }

  @override
  Widget build(BuildContext context) {
    final themeProvider = Provider.of<ThemeProvider>(context);

    return IdleLogoutWrapper(
      child: MaterialApp(
        title: 'مجوهرات خالد',
        navigatorObservers: [routeObserver],
        builder: (context, widget) {
          // تخصيص widget الخطأ
          ErrorWidget.builder = (FlutterErrorDetails errorDetails) {
            return Scaffold(
              backgroundColor: const Color(0xFF222222),
              body: Center(
                child: Container(
                  padding: const EdgeInsets.all(24),
                  margin: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.red.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.red, width: 2),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.error_outline,
                        color: Colors.red,
                        size: 64,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        kDebugMode ? 'خطأ في العرض' : 'حدث خطأ',
                        style: const TextStyle(
                          color: Colors.red,
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      if (kDebugMode) ...[
                        const SizedBox(height: 12),
                        Text(
                          errorDetails.exception.toString(),
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 14,
                          ),
                          textAlign: TextAlign.center,
                          maxLines: 5,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          };

          // a closed year's archive says so above every screen (ADR-044)
          if (widget != null) {
            return ArchiveBanner(child: ServerAddressBanner(child: AppUpdateBanner(child: widget)));
          }
          throw StateError('widget is null');
        },

        // 🎨 نظام الثيم الموحد
        theme: LightTheme.theme, // الوضع الفاتح
        darkTheme: DarkTheme.theme, // الوضع الداكن
        themeMode: themeProvider.themeMode, // الوضع الحالي

        locale: _locale,
        supportedLocales: const [Locale('ar'), Locale('en')],
        localizationsDelegates: [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        routes: {
          '/add_item': (context) => Consumer<AuthProvider>(
            builder: (context, auth, _) {
              if (auth.isAuthenticated) {
                return AddItemScreenEnhanced(api: ApiService());
              }
              return const LoginScreen();
            },
          ),
          '/items': (context) => Consumer<AuthProvider>(
            builder: (context, auth, _) {
              if (auth.isAuthenticated) {
                return ItemsOrPiecesScreen(api: ApiService());
              }
              return const LoginScreen();
            },
          ),
          '/setup': (context) => AuthGate(
            onToggleLocale: _toggleLocale,
            isArabic: _locale.languageCode == 'ar',
          ),
        },
        onUnknownRoute: (settings) {
          // معالجة الصفحات غير الموجودة (404)
          // إعادة التوجيه للصفحة الرئيسية تلقائياً
          return MaterialPageRoute(
            builder: (context) => AuthGate(
              onToggleLocale: _toggleLocale,
              isArabic: _locale.languageCode == 'ar',
            ),
          );
        },
        home: AuthGate(
          onToggleLocale: _toggleLocale,
          isArabic: _locale.languageCode == 'ar',
        ),
        debugShowCheckedModeBanner: false,
      ),
    );
  }
}

class IdleLogoutWrapper extends StatefulWidget {
  final Widget child;

  const IdleLogoutWrapper({super.key, required this.child});

  @override
  State<IdleLogoutWrapper> createState() => _IdleLogoutWrapperState();
}

class _IdleLogoutWrapperState extends State<IdleLogoutWrapper>
    with WidgetsBindingObserver {
  Timer? _timer;
  DateTime _lastActivityAt = DateTime.now();

  void _onAuthInvalidation() {
    final err = ApiService.authInvalidation.value;
    if (err == null) return;
    // Clear first to prevent re-entrancy.
    ApiService.authInvalidation.value = null;
    final auth = context.read<AuthProvider>();
    if (auth.isAuthenticated) {
      auth.logout();
    }
  }

  bool _onKeyEvent(KeyEvent event) {
    _recordActivity();
    return false;
  }

  Duration _idleTimeoutFor(SettingsProvider settings) {
    if (!settings.idleTimeoutEnabled) {
      return Duration.zero;
    }
    final minutes = settings.idleTimeoutMinutes;
    if (minutes <= 0) {
      return Duration.zero;
    }
    return Duration(minutes: minutes);
  }

  void _recordActivity() {
    _lastActivityAt = DateTime.now();
    _restartTimerIfNeeded();
  }

  void _restartTimerIfNeeded() {
    if (!mounted) return;

    final auth = context.read<AuthProvider>();
    final settings = context.read<SettingsProvider>();
    if (!auth.isAuthenticated) {
      _timer?.cancel();
      _timer = null;
      return;
    }

    if (!settings.idleTimeoutEnabled) {
      _timer?.cancel();
      _timer = null;
      return;
    }

    final timeout = _idleTimeoutFor(settings);
    if (timeout == Duration.zero) {
      return;
    }

    _timer?.cancel();
    _timer = Timer(timeout, () {
      _handleTimeout();
    });
  }

  Future<void> _handleTimeout() async {
    if (!mounted) return;

    final auth = context.read<AuthProvider>();
    if (!auth.isAuthenticated) return;

    final settings = context.read<SettingsProvider>();

    final timeout = _idleTimeoutFor(settings);
    if (timeout == Duration.zero) return;

    final elapsed = DateTime.now().difference(_lastActivityAt);
    if (elapsed < timeout) {
      _restartTimerIfNeeded();
      return;
    }

    await auth.logout();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_onKeyEvent);
    ApiService.authInvalidation.addListener(_onAuthInvalidation);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _restartTimerIfNeeded();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _recordActivity();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(_onKeyEvent);
    ApiService.authInvalidation.removeListener(_onAuthInvalidation);
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Consumer2<AuthProvider, SettingsProvider>(
      builder: (context, auth, settings, _) {
        // Keep timer state synced with auth/settings changes.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _restartTimerIfNeeded();
        });

        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (_) => _recordActivity(),
          onPointerSignal: (_) => _recordActivity(),
          child: widget.child,
        );
      },
    );
  }
}

class AuthGate extends StatelessWidget {
  final VoidCallback? onToggleLocale;
  final bool isArabic;

  const AuthGate({
    super.key,
    required this.onToggleLocale,
    required this.isArabic,
  });

  @override
  Widget build(BuildContext context) {
    return Consumer<AuthProvider>(
      builder: (context, auth, _) {
        // The reader app on production (م4أ): no server address on this device yet -- asked first, then the
        // sign-in starts anew against it.
        if (!ServerAddress.instance.configured) {
          return ServerAddressScreen(onSaved: () => context.read<AuthProvider>().init());
        }

        // تحقق من الحالة المصادقة أولاً (قبل isLoading)
        // حتى لا يُدمَّر LoginScreen أثناء محاولة الدخول ويُعاد إنشاؤه جديداً.
        // LoginScreen تعرض حالة التحميل على زرها بنفسها.

        // التحميل الأولي للتطبيق فقط (فحص token المحفوظ عند البدء)
        // isInitializing = true فقط داخل init()، لا داخل login()
        if (auth.isInitializing) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }

        if (auth.isAuthenticated) {
          // signed in: is the release on the server what this reader carries (ADR-112 م4ب) -- once, then on resume
          AppUpdate.instance.checkAfterSignIn();
          if (auth.mustChangePassword) {
            return const ChangePasswordScreen(force: true);
          }
          return HomeScreenEnhanced(
            onToggleLocale: onToggleLocale,
            isArabic: isArabic,
          );
        }

        if (auth.needsSetup) {
          final currentRoute = ModalRoute.of(context)?.settings.name;
          if (currentRoute != '/setup') {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!context.mounted) return;
              Navigator.of(context).pushReplacementNamed('/setup');
            });
          }
          return const InitialSetupScreen();
        }

        const bool bypassFlag = bool.fromEnvironment(
          'BYPASS_AUTH_FOR_DEVELOPMENT',
          defaultValue: false,
        );
        if (kDebugMode && bypassFlag && !auth.needsSetup) {
          return HomeScreenEnhanced(
            onToggleLocale: onToggleLocale,
            isArabic: isArabic,
          );
        }

        return const LoginScreen();
      },
    );
  }
}
