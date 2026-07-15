import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucra_flutter/lucra_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(LucraMethodChannelService.channelName);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  void handle(Future<Object?>? Function(MethodCall call) handler) {
    messenger.setMockMethodCallHandler(channel, handler);
  }

  group('error mapping', () {
    // Mapping is asserted through public behavior: the mocked native handler
    // throws a PlatformException from joinTournament and the typed exception
    // must surface to the caller.
    Future<LucraMethodChannelService> initializedThrowingOnJoin(
        Object error) async {
      handle((call) async {
        if (call.method == 'joinTournament') throw error;
        return null;
      });
      final service = LucraMethodChannelService();
      await service.initialize(
          const LucraSdkConfig(
              environment: LucraEnvironment.sandbox, mobileKey: 'test-key'));
      return service;
    }

    test('native error codes surface as typed exceptions', () async {
      final cases = <String, Matcher>{
        LucraErrorCode.unavailable: isA<LucraUnavailableException>(),
        LucraErrorCode.notInitialized: isA<LucraNotInitializedException>(),
        LucraErrorCode.authentication: isA<LucraAuthenticationException>(),
        LucraErrorCode.location: isA<LucraLocationException>(),
        LucraErrorCode.complianceRequired:
            isA<LucraComplianceRequiredException>(),
        LucraErrorCode.insufficientFunds:
            isA<LucraInsufficientFundsException>(),
        LucraErrorCode.joinCancelled: isA<LucraJoinCancelledException>(),
        LucraErrorCode.alreadyJoined: isA<LucraAlreadyJoinedException>(),
        LucraErrorCode.missingExternalId:
            isA<LucraMissingExternalIdException>(),
      };
      for (final entry in cases.entries) {
        final service = await initializedThrowingOnJoin(
          PlatformException(code: entry.key),
        );
        await expectLater(
          service.joinTournament(tournamentId: 't'),
          throwsA(entry.value),
        );
      }
    });

    test('MissingPluginException surfaces as unavailable', () async {
      final service = await initializedThrowingOnJoin(
        MissingPluginException('no plugin'),
      );
      await expectLater(
        service.joinTournament(tournamentId: 't'),
        throwsA(isA<LucraUnavailableException>()),
      );
    });

    test('unknown platform code surfaces as LucraUnknownException keeping code',
        () async {
      final service = await initializedThrowingOnJoin(
        PlatformException(code: 'SOME_NATIVE_CODE', message: 'oops'),
      );
      await expectLater(
        service.joinTournament(tournamentId: 't'),
        throwsA(
          isA<LucraUnknownException>()
              .having((e) => e.code, 'code', 'SOME_NATIVE_CODE'),
        ),
      );
    });
  });

  group('initialize / signIn', () {
    test('initialize transitions to initialized', () async {
      handle((_) async => null);
      final service = LucraMethodChannelService();
      await service.initialize(
          const LucraSdkConfig(
              environment: LucraEnvironment.sandbox, mobileKey: 'test-key'));
      expect(service.initStatus, LucraInitStatus.initialized);
    });

    test('calling join before initialize throws NotInitialized', () async {
      final service = LucraMethodChannelService();
      expect(
        () => service.joinTournament(tournamentId: 'x'),
        throwsA(isA<LucraNotInitializedException>()),
      );
    });

    test('signIn with empty externalId throws MissingExternalId', () async {
      handle((_) async => null);
      final service = LucraMethodChannelService();
      await service.initialize(
          const LucraSdkConfig(
              environment: LucraEnvironment.sandbox, mobileKey: 'test-key'));
      expect(
        () => service.signIn(externalId: ''),
        throwsA(isA<LucraMissingExternalIdException>()),
      );
    });

    test('signIn is idempotent for same externalId', () async {
      var signInCalls = 0;
      handle((call) async {
        if (call.method == 'signIn') signInCalls++;
        return null;
      });
      final service = LucraMethodChannelService();
      await service.initialize(
          const LucraSdkConfig(
              environment: LucraEnvironment.sandbox, mobileKey: 'test-key'));
      await service.signIn(externalId: 'abc');
      await service.signIn(externalId: 'abc');
      expect(signInCalls, 1);
      expect(service.authStatus, LucraAuthStatus.signedIn);
    });

    test('submitUserScore forwards tournamentId and score', () async {
      MethodCall? captured;
      handle((call) async {
        captured = call;
        return null;
      });
      final service = LucraMethodChannelService();
      await service.initialize(
          const LucraSdkConfig(
              environment: LucraEnvironment.sandbox, mobileKey: 'test-key'));
      await service.submitUserScore(tournamentId: 't1', score: 42);
      expect(captured?.method, 'submitUserScore');
      expect(captured?.arguments['tournamentId'], 't1');
      expect(captured?.arguments['score'], 42);
    });

    test('submitUserScore before initialize throws NotInitialized', () async {
      final service = LucraMethodChannelService();
      expect(
        () => service.submitUserScore(tournamentId: 't', score: 1),
        throwsA(isA<LucraNotInitializedException>()),
      );
    });

    test('join maps native location error to LucraLocationException', () async {
      handle((call) async {
        if (call.method == 'joinTournament') {
          throw PlatformException(code: LucraErrorCode.location);
        }
        return null;
      });
      final service = LucraMethodChannelService();
      await service.initialize(
          const LucraSdkConfig(
              environment: LucraEnvironment.sandbox, mobileKey: 'test-key'));
      expect(
        () => service.joinTournament(tournamentId: 't'),
        throwsA(isA<LucraLocationException>()),
      );
    });

    test('joinTournament forwards tournamentId and joinCode', () async {
      MethodCall? captured;
      handle((call) async {
        captured = call;
        return null;
      });
      final service = LucraMethodChannelService();
      await service.initialize(
          const LucraSdkConfig(
              environment: LucraEnvironment.sandbox, mobileKey: 'test-key'));
      await service.joinTournament(tournamentId: 't1', joinCode: 'A1B2C3D4');
      expect(captured?.method, 'joinTournament');
      expect(captured?.arguments['tournamentId'], 't1');
      expect(captured?.arguments['joinCode'], 'A1B2C3D4');
    });

    test('joinTournament omits joinCode when null', () async {
      MethodCall? captured;
      handle((call) async {
        captured = call;
        return null;
      });
      final service = LucraMethodChannelService();
      await service.initialize(
          const LucraSdkConfig(
              environment: LucraEnvironment.sandbox, mobileKey: 'test-key'));
      await service.joinTournament(tournamentId: 't1');
      expect((captured?.arguments as Map).containsKey('joinCode'), isFalse);
    });
  });

  group('getKycStatus', () {
    test('returns unknown before initialize without hitting the channel',
        () async {
      var called = false;
      handle((call) async {
        if (call.method == 'getKycStatus') called = true;
        return null;
      });
      final service = LucraMethodChannelService();
      expect(await service.getKycStatus(), LucraKycStatus.unknown);
      expect(called, isFalse);
    });

    test('maps native "verified"/"unverified" strings to the enum', () async {
      handle((call) async =>
          call.method == 'getKycStatus' ? 'verified' : null);
      final service = LucraMethodChannelService();
      await service.initialize(
          const LucraSdkConfig(
              environment: LucraEnvironment.sandbox, mobileKey: 'test-key'));
      expect(await service.getKycStatus(), LucraKycStatus.verified);

      handle((call) async =>
          call.method == 'getKycStatus' ? 'unverified' : null);
      expect(await service.getKycStatus(), LucraKycStatus.unverified);
    });

    test('resolves to unknown on unexpected value or platform error', () async {
      handle((call) async =>
          call.method == 'getKycStatus' ? 'weird-value' : null);
      final service = LucraMethodChannelService();
      await service.initialize(
          const LucraSdkConfig(
              environment: LucraEnvironment.sandbox, mobileKey: 'test-key'));
      expect(await service.getKycStatus(), LucraKycStatus.unknown);

      handle((call) async {
        if (call.method == 'getKycStatus') {
          throw PlatformException(code: 'BOOM');
        }
        return null;
      });
      expect(await service.getKycStatus(), LucraKycStatus.unknown);
    });

    test('caches a resolved status into the kycStatus getter', () async {
      handle((call) async =>
          call.method == 'getKycStatus' ? 'verified' : null);
      final service = LucraMethodChannelService();
      await service.initialize(
          const LucraSdkConfig(
              environment: LucraEnvironment.sandbox, mobileKey: 'test-key'));
      expect(await service.getKycStatus(), LucraKycStatus.verified);
      expect(service.kycStatus, LucraKycStatus.verified);
    });

    test('native push updates kycStatus and the stream', () async {
      handle((_) async => null);
      final service = LucraMethodChannelService();
      await service.initialize(
          const LucraSdkConfig(
              environment: LucraEnvironment.sandbox, mobileKey: 'test-key'));

      final emitted = <LucraKycStatus>[];
      final sub = service.kycStatusStream.listen(emitted.add);

      Future<void> pushKyc(String status) async {
        const codec = StandardMethodCodec();
        final data = codec.encodeMethodCall(
          MethodCall('onKycStatusChanged', status),
        );
        await messenger.handlePlatformMessage(
          LucraMethodChannelService.channelName,
          data,
          (_) {},
        );
      }

      await pushKyc('unverified');
      await pushKyc('verified');
      await sub.cancel();

      expect(service.kycStatus, LucraKycStatus.verified);
      expect(
        emitted,
        [LucraKycStatus.unverified, LucraKycStatus.verified],
      );
    });
  });

  group('getLoginStatus', () {
    test('returns unknown before initialize without hitting the channel',
        () async {
      var called = false;
      handle((call) async {
        if (call.method == 'getLoginStatus') called = true;
        return null;
      });
      final service = LucraMethodChannelService();
      expect(await service.getLoginStatus(), LucraLoginStatus.unknown);
      expect(called, isFalse);
    });

    test('maps native "loggedIn"/"loggedOut" strings to the enum', () async {
      handle((call) async =>
          call.method == 'getLoginStatus' ? 'loggedIn' : null);
      final service = LucraMethodChannelService();
      await service.initialize(
          const LucraSdkConfig(
              environment: LucraEnvironment.sandbox, mobileKey: 'test-key'));
      expect(await service.getLoginStatus(), LucraLoginStatus.loggedIn);
      expect(service.loginStatus, LucraLoginStatus.loggedIn);

      handle((call) async =>
          call.method == 'getLoginStatus' ? 'loggedOut' : null);
      expect(await service.getLoginStatus(), LucraLoginStatus.loggedOut);
    });

    test('resolves to unknown on unexpected value or platform error', () async {
      handle((call) async =>
          call.method == 'getLoginStatus' ? 'weird-value' : null);
      final service = LucraMethodChannelService();
      await service.initialize(
          const LucraSdkConfig(
              environment: LucraEnvironment.sandbox, mobileKey: 'test-key'));
      expect(await service.getLoginStatus(), LucraLoginStatus.unknown);

      handle((call) async {
        if (call.method == 'getLoginStatus') {
          throw PlatformException(code: 'BOOM');
        }
        return null;
      });
      expect(await service.getLoginStatus(), LucraLoginStatus.unknown);
    });

    test('native push updates loginStatus and the stream', () async {
      handle((_) async => null);
      final service = LucraMethodChannelService();
      await service.initialize(
          const LucraSdkConfig(
              environment: LucraEnvironment.sandbox, mobileKey: 'test-key'));

      final emitted = <LucraLoginStatus>[];
      final sub = service.loginStatusStream.listen(emitted.add);

      Future<void> pushLogin(String status) async {
        const codec = StandardMethodCodec();
        final data = codec.encodeMethodCall(
          MethodCall('onLoginStatusChanged', status),
        );
        await messenger.handlePlatformMessage(
          LucraMethodChannelService.channelName,
          data,
          (_) {},
        );
      }

      await pushLogin('loggedIn');
      await pushLogin('loggedOut');
      await sub.cancel();

      expect(service.loginStatus, LucraLoginStatus.loggedOut);
      expect(
        emitted,
        [LucraLoginStatus.loggedIn, LucraLoginStatus.loggedOut],
      );
    });
  });

  group('getBalance', () {
    test('returns null before initialize without hitting the channel',
        () async {
      var called = false;
      handle((call) async {
        if (call.method == 'getBalance') called = true;
        return null;
      });
      final service = LucraMethodChannelService();
      expect(await service.getBalance(), isNull);
      expect(called, isFalse);
    });

    test('maps the native num to a double and caches it', () async {
      handle((call) async => call.method == 'getBalance' ? 42 : null);
      final service = LucraMethodChannelService();
      await service.initialize(
          const LucraSdkConfig(
              environment: LucraEnvironment.sandbox, mobileKey: 'test-key'));
      expect(await service.getBalance(), 42.0);
      expect(service.balance, 42.0);
    });

    test('resolves to null on a null result or platform error', () async {
      handle((call) async => null);
      final service = LucraMethodChannelService();
      await service.initialize(
          const LucraSdkConfig(
              environment: LucraEnvironment.sandbox, mobileKey: 'test-key'));
      expect(await service.getBalance(), isNull);

      handle((call) async {
        if (call.method == 'getBalance') {
          throw PlatformException(code: 'BOOM');
        }
        return null;
      });
      expect(await service.getBalance(), isNull);
    });

    test('native push updates balance and the stream', () async {
      handle((_) async => null);
      final service = LucraMethodChannelService();
      await service.initialize(
          const LucraSdkConfig(
              environment: LucraEnvironment.sandbox, mobileKey: 'test-key'));

      final emitted = <double?>[];
      final sub = service.balanceStream.listen(emitted.add);

      Future<void> pushBalance(Object? balance) async {
        const codec = StandardMethodCodec();
        final data = codec.encodeMethodCall(
          MethodCall('onBalanceChanged', balance),
        );
        await messenger.handlePlatformMessage(
          LucraMethodChannelService.channelName,
          data,
          (_) {},
        );
      }

      await pushBalance(12.5);
      await pushBalance(null);
      await sub.cancel();

      expect(service.balance, isNull);
      expect(emitted, [12.5, null]);
    });
  });
}
