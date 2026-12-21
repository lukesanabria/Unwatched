//
//  OPMLParser.swift
//  Unwatched
//

import Foundation
import UnwatchedShared

class OPMLParser: NSObject, XMLParserDelegate {
    private let data: Data
    private var result = [SendableSubscription]()

    init(data: Data) {
        self.data = data
    }

    nonisolated static func subscriptions(in file: URL) throws -> [SendableSubscription] {
        let isSecureAccess = file.startAccessingSecurityScopedResource()
        defer {
            if isSecureAccess {
                file.stopAccessingSecurityScopedResource()
            }
        }
        let data = try Data(contentsOf: file)
        let found = file.pathExtension.lowercased() == "csv"
            ? TakeoutSubscriptionsCSV.parse(data)
            : OPMLParser(data: data).parse()
        return found.sorted { $0.title < $1.title }
    }

    func parse() -> [SendableSubscription] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return result
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        guard elementName == "outline",
              let xmlUrl = attributes["xmlUrl"],
              let components = URLComponents(string: xmlUrl) else {
            return
        }
        let title = attributes["title"] ?? attributes["text"]
        if let channelId = components.queryItems?.first(where: { $0.name == "channel_id" })?.value {
            result.append(SendableSubscription(title: title ?? channelId, youtubeChannelId: channelId))
        } else if let feedUrl = components.url {
            result.append(SendableSubscription(link: feedUrl, title: title ?? xmlUrl, isPodcast: true))
        }
    }
}

/// Google Takeout's YouTube `subscriptions.csv`: a header row, then
/// `Channel Id,Channel Url,Channel Title` per channel. Titles may be quoted and contain commas.
enum TakeoutSubscriptionsCSV {
    nonisolated static func parse(_ data: Data) -> [SendableSubscription] {
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        var seen = Set<String>()
        var result = [SendableSubscription]()
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = splitFields(String(line))
            guard let channelId = fields.first(where: isChannelId), seen.insert(channelId).inserted else {
                continue
            }
            let title = fields.count >= 3 ? fields[2] : ""
            result.append(SendableSubscription(title: title.isEmpty ? channelId : title, youtubeChannelId: channelId))
        }
        return result
    }

    private nonisolated static func isChannelId(_ field: String) -> Bool {
        field.count == 24 && field.hasPrefix("UC")
            && field.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    private nonisolated static func splitFields(_ line: String) -> [String] {
        var fields = [String]()
        var current = ""
        var inQuotes = false
        var chars = line.makeIterator()
        while let char = chars.next() {
            switch char {
            case "\"" where inQuotes:
                // A doubled quote inside quotes is a literal quote
                if let next = chars.next() {
                    if next == "\"" {
                        current.append("\"")
                    } else {
                        inQuotes = false
                        if next == "," {
                            fields.append(current.trimmingCharacters(in: .whitespaces))
                            current = ""
                        } else {
                            current.append(next)
                        }
                    }
                } else {
                    inQuotes = false
                }
            case "\"":
                inQuotes = true
            case "," where !inQuotes:
                fields.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            default:
                current.append(char)
            }
        }
        fields.append(current.trimmingCharacters(in: .whitespaces))
        return fields
    }
}
