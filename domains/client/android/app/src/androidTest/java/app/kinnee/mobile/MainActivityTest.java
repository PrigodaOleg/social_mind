package app.kinnee.mobile;

// Patrol e2e (patrol_test/): точка входа инструментации Patrol на Android.
// Шаблон «Old Android setup (Groovy)» из документации Patrol (версия в
// example/android/app/src/androidTest пакета patrol 4.12.0): параметризованный
// JUnit-раннер перечисляет Dart-тесты у приложения и запускает их по одному.
// Правки Gradle для него - в android/app/build.gradle (testInstrumentationRunner,
// оркестратор). Публикуемое приложение не меняется: файл живет только в
// androidTest source set.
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
        instrumentation.runDartTest(dartTestName);
    }
}
