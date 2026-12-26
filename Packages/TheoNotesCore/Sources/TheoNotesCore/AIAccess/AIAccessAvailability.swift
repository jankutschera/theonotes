// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation

/// Whether this build offers AI access from anywhere and where the service is. A build that does not offer it shows no settings, schedules nothing, contacts no address and
/// ignores `theonotes://ai-approve`.
public enum AIAccessAvailability {
    /// Info.plist key written from the build setting `THEONOTES_AI_ACCESS`.
    public static let infoKey = "THEONOTES_AIAccessAvailable"

    /// True only when the build was made with THEONOTES_AI_ACCESS = YES. A missing key, an unsubstituted
    /// `$(THEONOTES_AI_ACCESS)` or any other text is false.
    public static func isAvailable(bundle: Bundle = .main) -> Bool { isAvailable(infoDictionary: bundle.infoDictionary) }

    public static func isAvailable(infoDictionary: [String: Any]?) -> Bool {
        switch infoDictionary?[infoKey] {
        case let text as String: text == "YES"
        case let flag as Bool: flag
        default: false
        }
    }

    /// The address of the service. One constant; only the dev-identity app can point somewhere else.
    public static let serviceURL = URL(string: "https://ai.theonotes.app")!
    public static let addressEnvironmentKey = "THEONOTES_AI_ACCESS_URL"

    /// `serviceURL`, or in the dev-identity app the address named by the environment (https, or http for this Mac only).
    public static func baseURL(identity: AppIdentity = .current, environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        guard identity == .dev, let text = environment[addressEnvironmentKey], let url = URL(string: text),
              let host = url.host?.lowercased(), url.user == nil, url.query == nil else { return serviceURL }
        let local = host == "localhost" || host == "127.0.0.1"
        guard url.scheme == "https" || (url.scheme == "http" && local) else { return serviceURL }
        return url
    }

    /// An approval code as the service writes it: 8 characters of `ABCDEFGHJKLMNPQRSTUVWXYZ23456789`.
    public static func isValidApprovalCode(_ code: String) -> Bool {
        code.count == 8 && code.allSatisfy { "ABCDEFGHJKLMNPQRSTUVWXYZ23456789".contains($0) }
    }

    /// Like `approvalCode(from:)`, but nil in a build that does not offer AI access.
    public static func approvalCode(from url: URL, infoDictionary: [String: Any]?) -> String? {
        isAvailable(infoDictionary: infoDictionary) ? approvalCode(from: url) : nil
    }

    /// The code of a `theonotes://ai-approve?code=…` link, or nil for any other URL or a bad code.
    public static func approvalCode(from url: URL) -> String? {
        guard url.scheme?.lowercased() == "theonotes", url.host?.lowercased() == "ai-approve",
              let code = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "code" })?.value,
              isValidApprovalCode(code) else { return nil }
        return code
    }
}
