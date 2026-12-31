import Foundation

/// Facts about how the process was launched.
enum RuntimeEnvironment {
    /// True inside an XCTest run. The test bundle is hosted in
    /// Yield.app, so the app's own code runs there with the user's
    /// real preferences and notification centre: the few places that
    /// must not touch those under test check this. Read once — the
    /// lookup copies the whole environment.
    static let isRunningTests =
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
}

extension UserDefaults {
    /// Yield's preferences: what the app reads and writes everywhere it
    /// would otherwise say `UserDefaults.standard`.
    ///
    /// In the app it is `.standard`. In a test run it is a scratch
    /// suite, emptied as the run starts. The tests are hosted in
    /// Yield.app, so `.standard` there is the real `com.yield` domain:
    /// tests used to switch the theme and text size of the copy of
    /// Yield you were running, and read your own weekly target and
    /// sign-in into their fixtures.
    ///
    /// `@AppStorage` in the views still reads `.standard`; no test
    /// writes through one.
    static let yield: UserDefaults = {
        guard RuntimeEnvironment.isRunningTests else { return .standard }
        let suite = "com.yield.tests.app"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }()
}
