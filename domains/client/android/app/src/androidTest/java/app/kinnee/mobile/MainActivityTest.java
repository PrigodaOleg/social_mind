package app.kinnee.mobile;

import androidx.test.platform.app.InstrumentationRegistry;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.junit.runners.Parameterized;
import org.junit.runners.Parameterized.Parameters;
import pl.leancode.patrol.PatrolJUnitRunner;

@RunWith(Parameterized.class)
public class MainActivityTest {
    @Parameters(name = "{0}")
    public static Object[] testCases() {
        PatrolJUnitRunner instrumentation = (PatrolJUnitRunner) InstrumentationRegistry.getInstrumentation();
        instrumentation.setUp(MainActivity.class);
        instrumentation.waitForPatrolAppService();
        return instrumentation.listDartTests();
    }

    public MainActivityTest(String dartTestName) {
        this.dartTestName = dartTestName;
    }

    private final String dartTestName;

    @Test
    public void runDartTest() {
        PatrolJUnitRunner instrumentation = (PatrolJUnitRunner) InstrumentationRegistry.getInstrumentation();
        // POST_NOTIFICATIONS перед КАЖДЫМ Dart-тестом (гонка 16.12, см.
        // AGENTS.md): свежеустановленный пакет без granted права на первом
        // requestNotificationsPermission() получает системный диалог,
        // PermissionController обновляет права uid и Android ПЕРЕСОЗДАЁТ
        // MainActivity — FlutterEngine с тестовым изолятом погибает.
        // Грант именно здесь, а не в @Parameters и не adb'ем до прогона:
        // orchestrator с clearPackageData делает pm clear ПЕРЕД каждым
        // тестом и сбрасывает runtime-права, `patrol test` переустанавливает
        // пакет. UiAutomation выдаёт право после очистки, до запуска
        // Dart-тела (диалог не успевает появиться).
        // 2-арг grantRuntimePermission — API 23+ (minSdk 24 покрывает);
        // 3-арг перегрузка принимает Context (API 31+), не UserHandle.
        // Пакет — ЦЕЛЕВОГО приложения (getTargetContext): getContext() —
        // контекст тестового пакета app.kinnee.mobile.test, грант уходит в
        // него («isn't requested by package app.kinnee.mobile.test»), право
        // приложения остается не выданным, диалог убивает изолят.
        try {
            String pkg = instrumentation.getTargetContext().getPackageName();
            instrumentation.getUiAutomation()
                .grantRuntimePermission(pkg, "android.permission.POST_NOTIFICATIONS");
        } catch (Exception e) {
            // Не роняем прогон: право могло быть выдано adb'ем или системой.
            System.out.println("Patrol: POST_NOTIFICATIONS grant skipped: " + e);
        }
        instrumentation.runDartTest(dartTestName);
    }
}
