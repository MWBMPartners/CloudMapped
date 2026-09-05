// =============================================================================
// CloudMapped — FingerprintingSource.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   A wrapper that works out a fingerprint of a file WHILE it is being sent,
//   without reading it twice and without holding it in memory.
//
// WHY IT IS NEEDED, AND WHY THE SERVICE CANNOT SIMPLY BE ASKED
//   A fingerprint — a short value computed from every byte, where any change to
//   the content produces a different value — is the only evidence that says the
//   bytes are the bytes. A matching length says almost nothing.
//
//   Object storage will give you one, but only sometimes. For a file sent in one
//   piece, the marker it returns IS a fingerprint of the content. For a file
//   sent in several pieces it is a fingerprint of the pieces' fingerprints, with
//   the number of pieces on the end — a value that matches nothing computed from
//   the file itself. And for a file in a bucket that encrypts what it stores, it
//   is not a fingerprint of the content at all.
//
//   So exactly the files where a fingerprint matters most — the large ones, the
//   ones that took an hour to send — are the ones the service will not give one
//   for.
//
//   The answer is to work it out ourselves, on the way past.
//
// WHAT THIS UNLOCKS
//   Recording it against the file means a later download can be checked against
//   it — which is what makes carrying on from a part-finished download safe at
//   all, since that requires a fingerprint to be available at the end and the
//   service usually will not supply one.
//
// WHY IT COSTS ALMOST NOTHING
//   The bytes are already passing through. They are hashed as they go, in the
//   same pieces they are already being read in, so nothing extra is held and the
//   file is never read a second time.
// =============================================================================

import Foundation
import CryptoKit
import CloudMappedCore

/// Wraps a source of bytes and works out their fingerprint on the way past.
///
/// The fingerprint is only available once everything has been read, which is the
/// honest shape: you cannot know the fingerprint of a file until you have seen
/// all of it, and pretending otherwise is how a half-read file gets a confident
/// value attached to it.
public struct FingerprintingSource: PayloadSource {

    private let inner: any PayloadSource
    private let workings: Workings

    public init(_ inner: any PayloadSource) {
        self.inner = inner
        self.workings = Workings()
    }

    public var totalBytes: Int64? { inner.totalBytes }

    public func chunks(ofAtMost maxBytes: Int) -> ByteChunks {
        let inner = self.inner
        let workings = self.workings
        return ByteChunks {
            // A fresh reading of the source means a fresh fingerprint. Carrying
            // one over from a previous reading would attach the first file's
            // value to the second one's bytes.
            workings.startAgain()
            let readNext = inner.chunks(ofAtMost: maxBytes).reader()
            return {
                guard let piece = try await readNext() else {
                    workings.finish()
                    return nil
                }
                workings.add(piece)
                return piece
            }
        }
    }

    /// The fingerprint, once everything has been read.
    ///
    /// `nil` until then, deliberately. A value offered before the last byte has
    /// gone past would be a fingerprint of part of a file presented as one of
    /// the whole — and something would compare it, and it would match nothing.
    public var fingerprint: String? { workings.fingerprint }

    /// How many bytes actually went past. Worth having separately from the
    /// source's own idea of its size: if they disagree, the source was wrong
    /// about itself and what was sent is not what was promised.
    public var bytesSeen: Int64 { workings.bytesSeen }

    /// The running sum, shared between the reader and whoever asks afterwards.
    ///
    /// A locked box rather than an actor: the reading side is already inside an
    /// asynchronous call and does not need another hop, and asking for the
    /// answer afterwards must not have to be asynchronous — a caller reading a
    /// result should not have to wait for anything.
    private final class Workings: @unchecked Sendable {
        private let lock = NSLock()
        private var hasher = SHA256()
        private var finished: String?
        private var seen: Int64 = 0

        func startAgain() {
            lock.lock(); defer { lock.unlock() }
            hasher = SHA256()
            finished = nil
            seen = 0
        }

        func add(_ piece: Data) {
            lock.lock(); defer { lock.unlock() }
            guard finished == nil else { return }
            hasher.update(data: piece)
            seen += Int64(piece.count)
        }

        func finish() {
            lock.lock(); defer { lock.unlock() }
            guard finished == nil else { return }
            finished = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }

        var fingerprint: String? { lock.lock(); defer { lock.unlock() }; return finished }
        var bytesSeen: Int64 { lock.lock(); defer { lock.unlock() }; return seen }
    }
}
