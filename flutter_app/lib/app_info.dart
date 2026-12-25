/// Single source of truth for the app version shown in the UI, HTTP user agent and update checks.
/// Keep in sync with `pubspec.yaml`, `rust/Cargo.toml` and `android/app/build.gradle.kts` (versions
/// flow from pubspec through Flutter's Gradle plugin).
const String kAppVersion = '0.2.0';
const int kBuildNumber = 2;

const String kAppVersionLabel = 'Version $kAppVersion · build $kBuildNumber';
const String kAppVersionWithBuild = '$kAppVersion (build $kBuildNumber)';
const String kAppVersionShort = 'Version $kAppVersion';

const String kUpdateFeedUrl = 'https://api.github.com/repos/beyondreasonn/Henka/releases?per_page=20';
const String kReleasePageUrl = 'https://github.com/beyondreasonn/Henka/releases';
