// =============================================================================
// CloudMapped — S3XML.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   S3 answers in XML. This reads that XML into a simple tree of named boxes so
//   the rest of the code can ask for "the UploadId" rather than hunting through
//   text.
//
// WHY NOT JUST SEARCH THE TEXT
//   The transport does exactly that for one thing — the error code — because it
//   is a single value and a wrong answer there is harmless. Listings are
//   different: a listing is a repeated structure, and picking values out of it
//   with text searching goes wrong quietly, which is the worst way for it to go
//   wrong. A file could be missed from a listing and nothing would look broken.
//
// WHY APPLE'S PARSER RATHER THAN A LIBRARY
//   §99 says use what the operating system already provides before adding a
//   dependency. `XMLParser` ships with macOS.
//
// A NOTE ON SAFETY
//   Everything here is answers from a remote server, which §160 says to treat as
//   untrusted. Two specific defences: external entity resolution is switched off
//   (so the reply cannot make us fetch a file or a URL of its choosing), and the
//   reply has to be under a size ceiling before we will parse it at all.
// =============================================================================

import Foundation

/// One element from an S3 reply.
struct S3XMLNode: Sendable {
    let name: String
    var text: String
    var children: [S3XMLNode]

    /// The first child with this name, if there is one.
    func first(_ name: String) -> S3XMLNode? { children.first { $0.name == name } }

    /// Every child with this name, in the order they appeared. Order matters:
    /// a listing's entries and a multi-part upload's parts are both sequences.
    func all(_ name: String) -> [S3XMLNode] { children.filter { $0.name == name } }

    /// The text of the first child with this name, EXACTLY as it appeared.
    ///
    /// Exactly is the important word. An object key of `" report.txt "` is a
    /// different object from `"report.txt"`, and both are valid. An earlier
    /// version tidied the whitespace off every value, which merged the two into
    /// one — so deleting the item that stood for the spaced name would have
    /// deleted the other file instead. Cross-review R-006 (finding 3).
    func value(_ name: String) -> String? { first(name)?.text }

    /// The same, with surrounding whitespace removed.
    ///
    /// For values where whitespace is only formatting: `true`/`false` flags,
    /// numbers, timestamps. Never for a key or a prefix.
    func tidyValue(_ name: String) -> String? {
        value(name)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The text of the first child with this name, read as a whole number.
    func integer(_ name: String) -> Int64? { tidyValue(name).flatMap(Int64.init) }
}

enum S3XML {
    /// The largest reply we will parse. A listing of a thousand objects is well
    /// under a megabyte; anything approaching this is either a mistake or an
    /// attempt to exhaust memory, and both should stop here.
    static let maximumBytes = 16 * 1024 * 1024

    /// Reads a reply into a tree. Returns `nil` if it is empty, too large, or
    /// not valid XML — the caller then reports a clear failure rather than
    /// acting on a half-read answer.
    static func parse(_ data: Data) -> S3XMLNode? {
        guard !data.isEmpty, data.count <= maximumBytes else { return nil }

        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.delegate = builder
        // Off by default, but stated explicitly because it is a security
        // property and a future maintainer should see it was a decision.
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else { return nil }
        return builder.root
    }

    /// Collects elements as the parser walks the document.
    ///
    /// A class because `XMLParser` requires a delegate object. It never leaves
    /// this function, so there is no concurrency question about it.
    private final class Builder: NSObject, XMLParserDelegate {
        var root: S3XMLNode?
        private var stack: [S3XMLNode] = []

        func parser(_ parser: XMLParser, didStartElement name: String,
                    namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String]) {
            stack.append(S3XMLNode(name: name, text: "", children: []))
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard !stack.isEmpty else { return }
            stack[stack.count - 1].text += string
        }

        func parser(_ parser: XMLParser, didEndElement name: String,
                    namespaceURI: String?, qualifiedName: String?) {
            guard let finished = stack.popLast() else { return }
            // The text is kept exactly as it arrived. See `value(_:)` above for
            // why tidying it here was a data-loss defect.
            if stack.isEmpty {
                root = finished
            } else {
                stack[stack.count - 1].children.append(finished)
            }
        }
    }

    /// Escapes a value so it is safe to put inside an element we are sending.
    ///
    /// This matters more than it looks. Object keys come from filenames, and a
    /// filename containing `&` or `<` would otherwise produce XML S3 rejects —
    /// or, worse, XML that means something different from what was intended.
    static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&apos;"
            default: out.append(character)
            }
        }
        return out
    }
}
