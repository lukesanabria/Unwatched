//
//  VideoDownloadErrorCode.swift
//  UnwatchedShared
//

import Foundation

/// What the app itself finds wrong, where the system reports no error.
enum VideoDownloadProblem: Int {
    /// HLS finished, but nothing is where the system said it put the package.
    case packageMissing = 1
    /// HLS finished, and the system never said where.
    case locationUnknown = 2
    /// The 360p file finished, but it isn't there.
    case fileMissing = 3
    /// The 360p file couldn't be moved into the downloads folder.
    case fileNotMoved = 4
    /// The app was closed, and the system isn't downloading either.
    case interrupted = 5

    static let domain = "WuTube"

    func error(because underlying: (any Error)? = nil) -> NSError {
        NSError(domain: Self.domain, code: rawValue, userInfo: underlying.map { [NSUnderlyingErrorKey: $0] } ?? [:])
    }
}

/// The line below a failed download's reason, so a screenshot tells what really happened.
///
/// Only domains, numbers and case names: never an error's own text, which can hold links and paths.
enum VideoDownloadErrorCode {
    /// For example "AVFoundationErrorDomain -11800 / CoreMediaErrorDomain -12660 HTTP 403", outermost first.
    static func describe(_ error: any Error) -> String {
        switch error {
        case let error as VideoDownloadFailure: describe(error)
        case let error as APIError: describe(error)
        default: chain(error as NSError).map(describe).joined(separator: " / ")
        }
    }

    /// - Parameter codes: in the order they happened; repeated ones are shown once.
    static func text(_ message: String, codes: [String?], build: String? = currentBuild) -> String {
        var shown = [String]()
        for case let code? in codes where !shown.contains(code) {
            shown.append(code)
        }
        guard !shown.isEmpty else { return message }
        let code = shown.joined(separator: " → ") + (build.map { " (build \($0))" } ?? "")
        return message + "\n" + String(localized: "Error code: \(code)")
    }

    static var currentBuild: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }

    /// The error and what it was caused by, outermost first: AVFoundation wraps the real reason.
    static func chain(_ error: NSError) -> [NSError] {
        var chain = [error]
        while chain.count < 5, let next = chain.last?.underlyingErrors.first {
            chain.append(next as NSError)
        }
        return chain
    }

    /// An HLS download names a refused segment only in its text: "CoreMediaErrorDomain error -12660 - HTTP 403: Forbidden".
    static func httpStatus(_ error: NSError) -> Int? {
        guard error.domain == "CoreMediaErrorDomain",
              let match = error.localizedDescription.firstMatch(of: #/HTTP (\d{3})/#) else { return nil }
        return Int(match.1)
    }

    private static func describe(_ error: NSError) -> String {
        // a domain is a name; anything that could make it a link or a path is dropped
        let domain = error.domain.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_") }
        return "\(domain.prefix(40)) \(error.code)" + (httpStatus(error).map { " HTTP \($0)" } ?? "")
    }

    private static func describe(_ failure: VideoDownloadFailure) -> String {
        switch failure {
        case .http(let status): "HTTP \(status)"
        case .noStream: "YouTube noStream"
        case .cancelled: "WuTube cancelled"
        case .diskFull: "WuTube diskFull"
        case .notSaved: "WuTube notSaved"
        case .connection: "WuTube connection"
        case .blocked: "YouTube blocked"
        case .noSession: "YouTube noSession"
        case .video: "YouTube video"
        case .unplayable: "YouTube unplayable"
        case .unreadable: "YouTube unreadable"
        case .other: "WuTube other"
        }
    }

    private static func describe(_ error: APIError) -> String {
        switch error {
        case .httpError(let status): "YouTube HTTP \(status)"
        case .decodingError: "YouTube decodingError"
        case .notAuthenticated: "YouTube notAuthenticated"
        case .unavailable: "YouTube unavailable"
        case .removed: "YouTube removed"
        case .invalidURL: "YouTube invalidURL"
        case .ipBlocked: "YouTube ipBlocked"
        case .botCheck: "YouTube botCheck"
        case .signInRequired: "YouTube signInRequired"
        case .ageRestricted: "YouTube ageRestricted"
        case .scheduled: "YouTube scheduled"
        }
    }
}
