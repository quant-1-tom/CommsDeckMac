//
//  AppVersion.swift
//  CommsDeck
//
//  The version shown in the app. The version is the VERSION file at release time, and the
//  build is the commit count when the app was built (see scripts/make-app.sh).
//

import Foundation

enum AppVersion {

    /// The version number alone, such as "0.3.0". Nil outside an app bundle.
    static var number: String? {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    }

    /// For example "Version 0.3.0 (build 42)". Outside an app bundle, such as `swift run`, it says so.
    static var label: String {
        let info = Bundle.main.infoDictionary ?? [:]
        guard let version = info["CFBundleShortVersionString"] as? String else {
            return "Development build"
        }
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "Version \(version) (build \(build))"
    }
}
