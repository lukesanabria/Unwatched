//
//  VideoDownloadFailure.swift
//  UnwatchedShared
//

import Foundation

/// Why a download went wrong: whether trying again can help, and what the viewer is told.
///
/// Only Foundation and `APIError` here, so scripts/ci/test-downloads.sh can test it without building the app.
public enum VideoDownloadFailure: Error, Equatable, Sendable {
    /// Stopped by the viewer, or by the system when the app is force-quit.
    case cancelled
    case diskFull
    case notSaved
    /// Offline, timed out, or the connection dropped.
    case connection
    /// YouTube wants proof that this isn't a bot. Asking again prolongs it.
    case blocked
    /// The watch page didn't load, and YouTube takes any request without its session for a bot.
    case noSession
    /// The video itself: sign-in or unavailable. Another client may still have it.
    case video(String)
    /// Age-restricted, removed, or not started yet: no client has it.
    case unplayable(String)
    case http(Int)
    case noStream
    case unreadable
    /// Anything else, with the domain and code so a report says what it was.
    case other(String)

    public enum Step: Equatable, Sendable {
        /// Carry on with the partial file and the same link after this many seconds.
        case resume(after: Double)
        /// Ask for a fresh link and start HLS again after this many seconds.
        case retryHLS(after: Double)
        case fallBackTo360p
        case giveUp
    }

    /// The pause before each HLS retry; as many retries as entries.
    static let retryPauses: [Double] = [3, 10]

    /// Whether what's saved so far may be worth resuming: a refused segment, a lost connection, or something unknown.
    var canResume: Bool {
        switch self {
        case .http, .connection, .other: true
        default: false
        }
    }

    /// What to do when resolving or downloading HLS failed and there's nothing to resume. `retries` is how many were already made.
    public func step(afterRetries retries: Int) -> Step {
        switch self {
        case .cancelled, .diskFull, .notSaved, .blocked, .unplayable:
            return .giveUp
        case .video:
            return .fallBackTo360p
        case .connection, .noSession, .http, .noStream, .unreadable, .other:
            if Self.retryPauses.indices.contains(retries) {
                return .retryHLS(after: Self.retryPauses[retries])
            }
            // the 360p file needs the same connection
            return self == .connection ? .giveUp : .fallBackTo360p
        }
    }

    /// What the viewer sees once nothing is left to try: the first thing that went wrong with HLS, which the
    /// fallback's own error would hide. Something only the viewer can fix always wins.
    /// - Parameter first: `message` of the first HLS failure, if there was one.
    public func finalMessage(first: String?, duringFallback: Bool) -> String {
        switch self {
        case .cancelled, .diskFull, .notSaved:
            return message
        case .blocked, .video, .unplayable:
            return duringFallback ? first ?? message : message
        default:
            return first ?? message
        }
    }

    public var message: String {
        switch self {
        case .cancelled:
            String(localized: "Download stopped")
        case .diskFull:
            String(localized: "Not enough storage on this device. Free up some space, then try again.")
        case .notSaved:
            String(localized: "The video couldn't be saved on this device. Check your storage, then try again.")
        case .connection:
            String(localized: "The connection to YouTube failed. Check your internet connection, then try again.")
        case .blocked:
            String(localized: """
            YouTube is blocking this network for now. Turn off any VPN, switch networks, or try again in an hour.
            """)
        case .noSession:
            String(localized: "YouTube didn't load properly. Check your connection or VPN, then try again.")
        case .video(let reason), .unplayable(let reason):
            reason
        case .http(let status) where status == 403 || status == 410:
            String(localized: "YouTube refused the video stream (HTTP \(status)). Try again in a few minutes.")
        case .http(let status):
            String(localized: "YouTube returned an error (HTTP \(status)). Try again later.")
        case .noStream:
            String(localized: "No downloadable stream for this video")
        case .unreadable:
            String(localized: "YouTube's answer couldn't be read. Try again later.")
        case .other(let code):
            String(localized: "The download failed (\(code)). Try again.")
        }
    }
}

// MARK: - From an error

public extension VideoDownloadFailure {
    /// - Parameter hasSession: whether YouTube's watch page gave a session to ask with.
    init(_ error: any Error, hasSession: Bool = true) {
        if let failure = error as? VideoDownloadFailure {
            self = failure
        } else if error is CancellationError {
            self = .cancelled
        } else if error is DecodingError {
            self = .unreadable
        } else if let error = error as? APIError {
            self = Self.from(error, hasSession: hasSession)
        } else {
            self = Self.from(Self.chain(error as NSError))
        }
    }

    private static func from(_ error: APIError, hasSession: Bool) -> VideoDownloadFailure {
        switch error {
        case .httpError(let status): .http(status)
        case .botCheck, .ipBlocked: hasSession ? .blocked : .noSession
        case .signInRequired: .video(error.localizedDescription)
        case .ageRestricted, .removed, .scheduled: .unplayable(error.localizedDescription)
        // what `parsePlayerInfo` says when a client only has links that can't be used
        case .unavailable(let reason) where reason.contains("require decryption"): .noStream
        case .unavailable(let reason): .video(reason)
        case .decodingError: .unreadable
        case .notAuthenticated, .invalidURL: .other(error.localizedDescription)
        }
    }

    /// The error and what it was caused by, outermost first: AVFoundation wraps the real reason.
    private static func chain(_ error: NSError) -> [NSError] {
        var chain = [error]
        while chain.count < 5, let next = chain.last?.userInfo[NSUnderlyingErrorKey] as? NSError {
            chain.append(next)
        }
        return chain
    }

    private static func from(_ chain: [NSError]) -> VideoDownloadFailure {
        if chain.contains(where: isDiskFull) { return .diskFull }
        if chain.contains(where: { $0.domain == NSURLErrorDomain && $0.code == NSURLErrorCancelled }) {
            return .cancelled
        }
        if let status = chain.lazy.compactMap(httpStatus).first { return .http(status) }
        if chain.contains(where: isNotSaved) { return .notSaved }
        if chain.contains(where: { $0.domain == NSURLErrorDomain && connectionCodes.contains($0.code) }) {
            return .connection
        }
        if chain.contains(where: { $0.domain == NSCocoaErrorDomain && $0.code == CocoaError.propertyListReadCorrupt.rawValue }) {
            return .unreadable
        }
        return .other(chain.map { "\($0.domain) \($0.code)" }.last ?? "")
    }

    private static func isDiskFull(_ error: NSError) -> Bool {
        switch error.domain {
        case NSPOSIXErrorDomain: error.code == Int(ENOSPC) || error.code == Int(EDQUOT)
        case NSCocoaErrorDomain: error.code == CocoaError.fileWriteOutOfSpace.rawValue
        // AVError.diskFull, without needing AVFoundation
        case "AVFoundationErrorDomain": error.code == -11807
        default: false
        }
    }

    private static func isNotSaved(_ error: NSError) -> Bool {
        switch error.domain {
        case NSURLErrorDomain:
            [NSURLErrorCannotCreateFile, NSURLErrorCannotOpenFile, NSURLErrorCannotCloseFile,
             NSURLErrorCannotWriteToFile, NSURLErrorCannotRemoveFile, NSURLErrorCannotMoveFile].contains(error.code)
        // the file write errors
        case NSCocoaErrorDomain: (512..<640).contains(error.code) || error.code == 642
        default: false
        }
    }

    private static let connectionCodes: Set<Int> = [
        NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost,
        NSURLErrorDNSLookupFailed, NSURLErrorNotConnectedToInternet, NSURLErrorSecureConnectionFailed,
        NSURLErrorInternationalRoamingOff, NSURLErrorCallIsActive, NSURLErrorDataNotAllowed
    ]

    /// An HLS download names a refused segment only in its text: "CoreMediaErrorDomain error -12660 - HTTP 403: Forbidden".
    private static func httpStatus(_ error: NSError) -> Int? {
        guard error.domain == "CoreMediaErrorDomain",
              let match = error.localizedDescription.firstMatch(of: #/HTTP (\d{3})/#) else { return nil }
        return Int(match.1)
    }
}
