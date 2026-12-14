import java.util.Properties

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
}

// 로컬 debug 모드. scripts/local-backend.py가 만든 local-backend.properties(gitignore)가 있을 때만 값이 채워진다.
// release 빌드에는 이 필드가 생기지 않는다.
val localBackend =
    Properties().apply {
        val file = rootProject.file("local-backend.properties")
        if (file.isFile) file.reader(Charsets.UTF_8).use { load(it) }
    }

// -Pnonanona.backend=test로 설정 파일이 있어도 테스트 구현체로 빌드한다(테스트 모드 E2E).
val localEnabled = localBackend.getProperty("backend") == "local" && providers.gradleProperty("nonanona.backend").orNull != "test"

fun localValue(name: String): String = "\"" + (if (localEnabled) localBackend.getProperty(name).orEmpty() else "") + "\""

fun releaseValue(name: String): String {
    val value = providers.gradleProperty("nonanona.release.$name").orNull.orEmpty()
    require(value.none { it.isWhitespace() || it == '"' || it == '\\' }) { "Invalid nonanona.release.$name" }
    return "\"$value\""
}

val releaseInviteHost = providers.gradleProperty("nonanona.release.inviteHost").orNull.orEmpty()
require(releaseInviteHost.isEmpty() || Regex("[a-z0-9-]+(\\.[a-z0-9-]+)+").matches(releaseInviteHost)) {
    "Invalid nonanona.release.inviteHost"
}

android {
    namespace = "app.nonanona"
    // Compose 1.12·lifecycle 2.11이 compileSdk 37 이상을 요구한다. AGP 9.3.1이 검증한 상한인 37.1을 쓴다.
    // 실행 동작은 targetSdk 36으로 그대로 둔다.
    compileSdk {
        version = release(37) { minorApiLevel = 1 }
    }

    defaultConfig {
        applicationId = "app.nonanona"
        minSdk = 26
        targetSdk = 36
        versionCode = 1
        versionName = "0.1.0"
    }

    buildTypes {
        debug {
            buildConfigField("String", "LOCAL_SUPABASE_URL", localValue("supabaseUrl"))
            buildConfigField("String", "LOCAL_PUBLISHABLE_KEY", localValue("publishableKey"))
            buildConfigField("String", "LOCAL_TEST_EMAIL", localValue("testEmail"))
            buildConfigField("String", "LOCAL_TEST_PASSWORD", localValue("testPassword"))
            // 가상 방장 계정. files/debug-processing.properties의 localAccount=host로 고른다(기본은 가상 회원).
            buildConfigField("String", "LOCAL_HOST_EMAIL", localValue("hostEmail"))
            buildConfigField("String", "LOCAL_HOST_PASSWORD", localValue("hostPassword"))
        }
        release {
            buildConfigField("String", "SUPABASE_URL", releaseValue("supabaseUrl"))
            buildConfigField("String", "SUPABASE_PUBLISHABLE_KEY", releaseValue("supabasePublishableKey"))
            buildConfigField("String", "GOOGLE_WEB_CLIENT_ID", releaseValue("googleWebClientId"))
            buildConfigField("String", "INVITE_HOST", "\"$releaseInviteHost\"")
            manifestPlaceholders["inviteHost"] = releaseInviteHost.ifEmpty { "invite.invalid" }
            // 서명 설정은 출시 준비에서 정한다. 로컬 release 빌드는 서명하지 않는다.
            isMinifyEnabled = false
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    lint {
        warningsAsErrors = false
        abortOnError = true
        checkReleaseBuilds = true
    }
}

androidComponents {
    onVariants(selector().withBuildType("release")) { variant ->
        variant.applicationId.set("app.moonpa.nonanona")
    }
}

// JVM 단위 시험이 저장소에서 직접 읽는 공통 fixture를 Gradle 입력에 등록한다.
tasks.withType<Test>().configureEach {
    val sharedFixtures =
        layout.projectDirectory.dir("../../fixtures").asFileTree.matching {
            include(
                "items/*.json",
                "items/receipt-i02.png",
                "korean/language-choice.json",
                "korean/proposal-fields.json",
                "masking/*.json",
                "masking/*.png",
                "receipts/ground-truth.json",
                "receipts/*.png",
                "settlement/examples.json",
                "settlement/fx-responses/*.json",
                "settlement/proposal-responses/ledger-*.json",
            )
        }
    inputs
        .files(sharedFixtures)
        .withPropertyName("sharedFixtures")
        .withPathSensitivity(PathSensitivity.RELATIVE)
}

dependencies {
    "releaseImplementation"(libs.credentials)
    "releaseImplementation"(libs.credentials.play.services.auth)
    "releaseImplementation"(libs.googleid)
    implementation(platform(libs.compose.bom))
    implementation(libs.compose.ui)
    implementation(libs.compose.material3)
    implementation(libs.compose.ui.tooling.preview)
    implementation(libs.compose.material3.adaptive)
    implementation(libs.compose.material3.adaptive.layout)
    implementation(libs.compose.material3.adaptive.navigation3)
    implementation(libs.activity.compose)
    implementation(libs.lifecycle.viewmodel.compose)
    implementation(libs.lifecycle.runtime.compose)
    implementation(libs.navigation3.ui)
    implementation(libs.mlkit.text.japanese)
    implementation(libs.mlkit.text.korean)
    implementation(libs.mlkit.translate)
    constraints {
        implementation(libs.okhttp) {
            because("ML Kit Translate pulls OkHttp 3.0.0; use the security fixes for CVE-2026-111943 and CVE-2021-0341")
        }
    }
    debugImplementation(libs.compose.ui.tooling)

    testImplementation(libs.junit)
    testImplementation(libs.org.json)
}
