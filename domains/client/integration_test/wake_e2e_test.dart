// Wake-verification e2e (roadmap step 14, iOS leg).
//
// Verifies the step-13 fix (#125): offline mutations must reach the server
// within 60s after the network returns, WITHOUT an app restart, and the
// resume-from-background path must wake the sync.
//
// Runs against PROD Firebase (dart-define CLOSERS_* values — the same ones
// the real app builds with). The NETWORK is cut/restored by the host
// orchestrator (macOS shell): the iOS simulator shares the Mac network
// stack, so `networksetup -setairportpower en1 off` is a real outage for
// the app under test. Handshake with the orchestrator goes through marker
// files in WAKE_HANDSHAKE_DIR (the simulator can read/write the Mac
// filesystem).
//
// Phases (single test, orchestrated round-trips):
//   P0 online    : register user + TaskList 'Wios-base' -> phase-ready
//   P1 offline A : host cuts Wi-Fi (cmd-off); rename list -> 'Wios',
//                  draft task; cycles must NOT reach the server
//                  -> phase-offline-done
//   P2 online A  : host restores Wi-Fi, writes cmd-on; server must show the
//                  rename + draft within 60s -> phase-delivered-1
//   P3 offline B : host cuts Wi-Fi (cmd-off2); draft task 2; simulated app
//                  pause (AppLifecycleListener wiring mirrors app.dart:
//                  onResume -> Repository.wakeRemoteStorages)
//                  -> phase-off2-done; host restores Wi-Fi BEFORE resume and
//                  writes cmd-resume; delivery <=60s -> phase-delivered-2
//                  -> phase-done
//
// Delivery is asserted SERVER-SIDE (direct RTDB reads under the account's
// own rules) — local sync flags are not trusted here.
//
// This file is verification-only: it does not modify production code.
// Prod data footprint: one throwaway account (<userId>@a.aa), one task list
// 'Wios', two draft tasks — same as the Android farm artifacts (cleanup is
// allowed until the first real users; see docs/ai/01-architecture.md).
import 'dart:io';

import 'package:path_provider/path_provider.dart' as pp;

import 'package:firebase_auth/firebase_auth.dart' as fb_auth;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart' as fb_db;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:kinnee/local_storage/isar/isar_storage.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository/repository.dart';

// PROD config, compile-time (dart-define) — the native FIRApp validates
// apiKey/appId and crashes the process on garbage, so these must be the
// real iOS values.
const prodProject = String.fromEnvironment('CLOSERS_PROJECT_ID');
const prodSenderId = String.fromEnvironment('CLOSERS_PROJECT_NUMBER');
const prodDbUrl = String.fromEnvironment('CLOSERS_DATABASE_URL');
const prodIosApiKey = String.fromEnvironment('CLOSERS_IOS_API_KEY');
const prodIosAppId = String.fromEnvironment('CLOSERS_IOS_APP_ID');

// Marker-file handshake directory, shared with the host orchestrator.
const handshakeDir = String.fromEnvironment('WAKE_HANDSHAKE_DIR');

// The instance name the real app registers prod under (User.settings
// default remote storage resolves Firebase.app by this name).
const defaultInstance = 'closers-cd24f';

// Handshake marker names (must stay in sync with the orchestrator).
const mReady = 'phase-ready';
const mCmdOff = 'cmd-off';
const mOfflineDone = 'phase-offline-done';
const mCmdOn = 'cmd-on';
const mDelivered1 = 'phase-delivered-1';
const mCmdOff2 = 'cmd-off2';
const mOffline2Done = 'phase-off2-done';
const mCmdResume = 'cmd-resume';
const mDelivered2 = 'phase-delivered-2';
const mDone = 'phase-done';
const _allMarkers = [
  mReady, mCmdOff, mOfflineDone, mCmdOn, mDelivered1,
  mCmdOff2, mOffline2Done, mCmdResume, mDelivered2, mDone,
];

/// Real IsarStorage reset: deletes the default-instance Isar files from the
/// app documents dir (same recipe as create_buttons_e2e_test.dart) so every
/// run starts from a clean local state without reinstalling the app.
Future<void> resetIsarFiles() async {
  final docsPath = (await pp.getApplicationDocumentsDirectory()).path;
  final dir = Directory(docsPath);
  if (!dir.existsSync()) return;
  final isarFileRegExp =
      RegExp(r'^default\.(isar|lock)$|^default\.isar\.');
  await for (final f in dir.list()) {
    if (f is File &&
        isarFileRegExp.hasMatch(f.path.split(Platform.pathSeparator).last)) {
      await f.delete();
    }
  }
}

class TestRepository extends Repository {
  TestRepository({super.localStorage, super.remoteStorages});

  @override
  late final knownRemoteStorages = <String, Function()>{
    'FirebaseRealtimeDatabase': () => FirebaseStorage(),
  };
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  // Tests are registered unconditionally (an early return from main()
  // leaves the host harness zero tests — 'No tests were found', exit 79;
  // see auth_e2e_test.dart for the iOS dart-define lesson).

  testWidgets(
    'wake: offline mutations deliver <=60s after network return (foreground + resume)',
    (WidgetTester tester) async {
      TestWidgetsFlutterBinding.ensureInitialized();

      // The handshake dir and prod defines must have reached the build.
      expect(handshakeDir, isNotEmpty,
          reason: 'pass --dart-define=WAKE_HANDSHAKE_DIR=<dir>');
      expect(prodProject, isNotEmpty, reason: 'CLOSERS_PROJECT_ID missing');
      expect(prodIosApiKey, startsWith('AIza'),
          reason: 'CLOSERS_IOS_API_KEY missing');
      expect(prodIosAppId, contains(':ios:'),
          reason: 'CLOSERS_IOS_APP_ID missing');
      expect(prodDbUrl, contains('firebasedatabase.app'),
          reason: 'this test must run against PROD, not an emulator');
      final dir = Directory(handshakeDir);
      dir.createSync(recursive: true);
      for (final m in _allMarkers) {
        final f = File('${dir.path}/$m');
        if (f.existsSync()) f.deleteSync();
      }

      void mark(String name, [String extra = '']) =>
          File('${dir.path}/$name').writeAsStringSync(
              '$extra\n${DateTime.now().toIso8601String()}\n');

      Future<void> waitForMarker(String name,
          {Duration timeout = const Duration(minutes: 8)}) async {
        final f = File('${dir.path}/$name');
        final deadline =
            DateTime.now().add(timeout);
        while (!f.existsSync()) {
          if (DateTime.now().isAfter(deadline)) {
            fail('Timed out waiting for marker $name');
          }
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
      }

      // Server-side probe: the RTDB rules allow any app account to read
      // models/$mid. Offline or not-yet-delivered -> null.
      //
      // The wire key for Model.title is 'title' (checked against prod
      // artifacts: TaskList 'Wpoco'/'Wa15'/... rows carry {'title': ...});
      // accept 'name' too for robustness.
      late final FirebaseApp app;
      late final fb_auth.FirebaseAuth auth;
      late final fb_db.FirebaseDatabase db;
      late final TestRepository repo;
      String? modelTitle(Map<Object?, Object?> v) =>
          (v['title'] ?? v['name']) as String?;
      Future<Map<Object?, Object?>?> serverModel(String id) async {
        try {
          final snap = await db.ref('models/$id').get().timeout(
              const Duration(seconds: 6));
          final v = snap.value;
          return v is Map ? v : null;
        } catch (_) {
          return null;
        }
      }

      setUpApp() async {
        app = await Firebase.initializeApp(
          name: defaultInstance,
          options: FirebaseOptions(
            apiKey: prodIosApiKey,
            appId: prodIosAppId,
            messagingSenderId: prodSenderId,
            projectId: prodProject,
            databaseURL: prodDbUrl,
          ),
        );
        auth = fb_auth.FirebaseAuth.instanceFor(app: app);
        db = fb_db.FirebaseDatabase.instanceFor(app: app);
        // REAL IsarStorage (not an in-memory fake): the sync loop's registry
        // heads / queue semantics are production ones. The failed in-memory
        // variant produced a duplicate-genesis registry collision (transaction
        // 1 rewritten -> append-only rules denied the batch, prod-identical
        // rules, 20.12.2026).
        await resetIsarFiles();
        repo = TestRepository(localStorage: IsarStorage());
      }

      // ---- P0: online setup -------------------------------------------------
      await setUpApp();

      final user = User(name: 'ios-wake-e2e');
      user.secret = 'wake-e2e-${DateTime.now().millisecondsSinceEpoch}';
      await repo.init();
      repo.me = user;
      await repo.initRemoteStorages();
      expect(await repo.createUserRemoteStorages(user.secret), isTrue,
          reason: 'prod account registration failed');
      expect(auth.currentUser?.email, '${user.id}@a.aa');

      // Wait for the user model to reach the server (background sync timer).
      var userOnServer = false;
      for (var i = 0; i < 30; i++) {
        if (await serverModel(user.id) != null) {
          userOnServer = true;
          break;
        }
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      if (!userOnServer) {
        await repo.syncWithRemoteStorage({user.id: user});
        userOnServer = await serverModel(user.id) != null;
      }
      expect(userOnServer, isTrue, reason: 'user model never reached prod');

      var list = TaskList(title: 'Wios-base');
      // Model.linkTo: the RECEIVER is the parent, the argument is the child
      // ("from this as a parent ---> to child"), same as the app's
      // task_lists.dart create flow (me.linkTo(newList)); it also persists
      // both models. The reversed variant put the TaskList into the User's
      // parents map and the rules denied the whole batch (20.12.2026).
      await repo.me.linkTo(list);
      var listOnServer = false;
      for (var i = 0; i < 60; i++) {
        final m = await serverModel(list.id);
        if (m != null && modelTitle(m) == 'Wios-base') {
          listOnServer = true;
          break;
        }
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      expect(listOnServer, isTrue,
          reason: "list 'Wios-base' never reached prod");
      mark(mReady);

      // ---- P1: offline round A (foreground network change) -----------------
      await waitForMarker(mCmdOff);
      list = list.copyWith(title: 'Wios');
      await repo.saveModel(list);
      final draft = Task(title: '', originatorId: repo.me.id);
      list.addTask(draft);
      await repo.saveModels([list, draft]);

      // While offline, cycles must defer: the rename must NOT reach the
      // server for at least 12s.
      for (var i = 0; i < 6; i++) {
        await Future<void>.delayed(const Duration(seconds: 2));
        final m = await serverModel(list.id);
        if (m != null && modelTitle(m) == 'Wios') {
          fail("rename reached the server while offline");
        }
      }
      mark(mOfflineDone);

      // ---- P2: network return A — delivery <=60s ---------------------------
      await waitForMarker(mCmdOn);
      final t0 = File('${dir.path}/$mCmdOn').lastModifiedSync();
      var delivered1 = false;
      DateTime? at;
      while (DateTime.now().isBefore(t0.add(const Duration(seconds: 90)))) {
        final lm = await serverModel(list.id);
        final dm = await serverModel(draft.id);
        if (lm != null && modelTitle(lm) == 'Wios' && dm != null) {
          delivered1 = true;
          at = DateTime.now();
          break;
        }
        await Future<void>.delayed(const Duration(seconds: 2));
      }
      expect(delivered1, isTrue,
          reason: 'offline batch A not delivered within 90s of network return');
      final delta1 = at!.difference(t0).inSeconds;
      expect(delta1, lessThanOrEqualTo(60),
          reason: 'delivery A took ${delta1}s after network return '
              '(criterion: <=60s)');
      mark(mDelivered1, 'delta=${delta1}s');

      // ---- P3: offline round B — resume-from-background wake ---------------
      await waitForMarker(mCmdOff2);
      final draft2 = Task(title: '', originatorId: repo.me.id);
      list.addTask(draft2);
      await repo.saveModels([list, draft2]);
      for (var i = 0; i < 6; i++) {
        await Future<void>.delayed(const Duration(seconds: 2));
        if (await serverModel(draft2.id) != null) {
          fail('draft2 reached the server while offline');
        }
      }

      // Simulate backgrounding via the canonical lifecycle ladder
      // (resumed -> inactive -> hidden -> paused): a direct resumed->paused
      // transition trips AppLifecycleListener's protocol assertions and the
      // onResume callback — our mirror of app.dart's wake wiring — never
      // fires (20.12.2026). The simulator app is not OS-suspended, so the
      // process stays alive; only the lifecycle callbacks are simulated.
      void toState(AppLifecycleState s) {
        WidgetsBinding.instance.handleAppLifecycleStateChanged(s);
      }

      // Held by WidgetsBinding for the rest of the test; no local reference
      // needed (analyzer: unused_local_variable is intentional to avoid).
      AppLifecycleListener(onResume: () {
        try {
          repo.wakeRemoteStorages();
        } catch (_) {}
      });
      toState(AppLifecycleState.inactive);
      toState(AppLifecycleState.hidden);
      toState(AppLifecycleState.paused);
      mark(mOffline2Done);

      // The host restores the network BEFORE the resume and then writes
      // cmd-resume — exactly the roadmap scenario (б). Resume walks the
      // ladder back: paused -> hidden -> inactive -> resumed.
      await waitForMarker(mCmdResume);
      final t0r = File('${dir.path}/$mCmdResume').lastModifiedSync();
      toState(AppLifecycleState.hidden);
      toState(AppLifecycleState.inactive);
      toState(AppLifecycleState.resumed);

      var delivered2 = false;
      DateTime? at2;
      while (DateTime.now().isBefore(t0r.add(const Duration(seconds: 90)))) {
        if (await serverModel(draft2.id) != null) {
          delivered2 = true;
          at2 = DateTime.now();
          break;
        }
        await Future<void>.delayed(const Duration(seconds: 2));
      }
      expect(delivered2, isTrue,
          reason: 'offline batch B not delivered within 90s of resume');
      final delta2 = at2!.difference(t0r).inSeconds;
      expect(delta2, lessThanOrEqualTo(60),
          reason: 'delivery B took ${delta2}s after resume '
              '(criterion: <=60s)');
      mark(mDelivered2, 'delta=${delta2}s');
      mark(mDone, 'ok');
    },
    timeout: const Timeout(Duration(minutes: 25)),
  );
}
