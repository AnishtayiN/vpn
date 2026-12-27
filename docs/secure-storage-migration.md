# flutter_secure_storage v10 → v11 migration plan

Current: `flutter_secure_storage: ^10.3.4` (see pubspec comment). v11
removes `AndroidOptions.encryptedSharedPreferences` and cannot read data
written by pre-v10 ciphers; v10 auto-migrates stored data to the new
ciphers, which is why we sit on v10 for at least one shipped release.

Plan, in a later release (not Phase 9):
1. Confirm a v10-based release has shipped and users have run it (data
   migrated on first read/write).
2. Bump to `^11.x`, remove any `encryptedSharedPreferences` option, keep
   `AndroidOptions()` defaults; verify `lib/services/secure_store.dart`
   and licence storage compile unchanged.
3. Data-migration test: write licence key + CF token + WARP account with
   v10 build, upgrade in place, assert all three still read back and the
   licence check passes; test on Android 7 (Legacy) and a current device.
4. Ship with a changelog note; keep a rollback build ready if reads fail.
