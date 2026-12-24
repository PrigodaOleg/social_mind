package app.kinnee.mobile;

import android.os.Build;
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

        // POST_NOTIFICATIONS до старта Dart-теста (гонка 16.12, см.
        // AGENTS.md): свежеустановленный пакет без granted права на первом
        // requestNotificationsPermission() получает системный диалог,
        // PermissionController обновляет права uid и Android ПЕРЕСОЗДАЁТ
        // MainActivity — FlutterEngine с тестовым изолятом погибает.
        // UiAutomation выдаёт право раньше любого Dart-кода, диалог не
        // появляется. `patrol test` переустанавливает пакет (права сбрасываются),
        // поэтому grant делаем здесь, а не adb'ем до прогона.
        try {
            String pkg = instrumentation.getContext().getPackageName();
            String perm = "android.permission.POST_NOTIFICATIONS";
            if (Build.VERSION.SDK_INT >= 33) {
                if (Build.VERSION.SDK_INT >= 26) {
                    instrumentation.getUiAutomation()
                        .grantRuntimePermission(pkg, perm, android.os.Process.myUserHandle());
                } else {
                    instrumentation.getUiAutomation().grantRuntimePermission(pkg, perm);
                }
            }
        } catch (Exception e) {
            // Не роняем прогон: на эмуляторах API < 33 права нет/не нужна.
            System.out.println("Patrol: POST_NOTIFICATIONS grant skipped: " + e);
        }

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
        instrumentation.runDartTest(dartTestName);
    }
}
