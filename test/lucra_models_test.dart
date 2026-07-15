import 'package:flutter_test/flutter_test.dart';
import 'package:lucra_flutter/lucra_flutter.dart';

void main() {
  group('LucraSdkConfig.toChannelArguments', () {
    test('includes environment, mobileKey, and autoJoin default', () {
      const config = LucraSdkConfig(
        environment: LucraEnvironment.sandbox,
        mobileKey: 'abc-123',
      );
      final args = config.toChannelArguments();
      expect(args['environment'], 'sandbox');
      expect(args['mobileKey'], 'abc-123');
      expect(args['autoJoinFreeTournaments'], isFalse);
      expect(args.containsKey('theme'), isFalse);
      expect(args.containsKey('iosUrlScheme'), isFalse);
      expect(args.containsKey('iosMerchantId'), isFalse);
    });

    test('includes iOS fields and theme when provided', () {
      const config = LucraSdkConfig(
        environment: LucraEnvironment.production,
        mobileKey: 'abc-123',
        iosUrlScheme: 'myapp',
        iosMerchantId: 'merchant.com.example.myapp',
        autoJoinFreeTournaments: true,
        theme: LucraTheme(
          primary: '#9F3549',
          secondary: '#B07D41',
          tertiary: '#532FAA',
        ),
      );
      final args = config.toChannelArguments();
      expect(args['environment'], 'production');
      expect(args['iosUrlScheme'], 'myapp');
      expect(args['iosMerchantId'], 'merchant.com.example.myapp');
      expect(args['autoJoinFreeTournaments'], isTrue);
      expect(args['theme'], {
        'primary': '#9F3549',
        'secondary': '#B07D41',
        'tertiary': '#532FAA',
        'onPrimary': '#FFFFFF',
        'onSecondary': '#FFFFFF',
        'onTertiary': '#FFFFFF',
      });
    });

    test('spreads extra values into the arguments', () {
      const config = LucraSdkConfig(
        environment: LucraEnvironment.sandbox,
        mobileKey: 'abc-123',
        extra: {'customFlag': true},
      );
      expect(config.toChannelArguments()['customFlag'], isTrue);
    });
  });

  group('LucraEnvironment.fromString', () {
    test('parses known values case-insensitively', () {
      expect(
        LucraEnvironment.fromString('Production'),
        LucraEnvironment.production,
      );
      expect(
        LucraEnvironment.fromString(' sandbox '),
        LucraEnvironment.sandbox,
      );
    });

    test('defaults to sandbox for missing/unknown values', () {
      expect(LucraEnvironment.fromString(null), LucraEnvironment.sandbox);
      expect(LucraEnvironment.fromString('prod??'), LucraEnvironment.sandbox);
    });
  });

  group('LucraJoinResult.fromChannel', () {
    test('parses all fields', () {
      final result = LucraJoinResult.fromChannel({
        'tournamentId': 't1',
        'entryId': 'e1',
        'joinedAt': '2026-07-15T10:00:00Z',
      });
      expect(result.tournamentId, 't1');
      expect(result.entryId, 'e1');
      expect(result.joinedAt, DateTime.utc(2026, 7, 15, 10));
    });

    test('tolerates missing/invalid fields', () {
      final result = LucraJoinResult.fromChannel({'joinedAt': 'not-a-date'});
      expect(result.tournamentId, '');
      expect(result.entryId, isNull);
      expect(result.joinedAt, isNull);
    });
  });

  group('LucraTournamentReward.fromChannel', () {
    test('falls back to "id" when "rewardId" is absent and keeps raw', () {
      final map = <Object?, Object?>{'id': 'r1', 'claimed': true};
      final reward = LucraTournamentReward.fromChannel(map);
      expect(reward.rewardId, 'r1');
      expect(reward.claimed, isTrue);
      expect(reward.raw, map);
    });

    test('non-bool claimed resolves to null', () {
      final reward =
          LucraTournamentReward.fromChannel({'rewardId': 'r1', 'claimed': 1});
      expect(reward.claimed, isNull);
    });
  });
}
