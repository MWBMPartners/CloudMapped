// =============================================================================
// CloudMapped — SFTPConversation.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   The bookkeeping that matches a server's answers to the questions we asked.
//
// WHY IT IS NOT TRIVIAL
//   SFTP lets several questions be outstanding at once, and that is not a
//   luxury — it is where the speed comes from. Waiting for each answer before
//   asking the next means every single block of a file costs a full round trip,
//   and on a connection with a tenth of a second of delay that is ten blocks a
//   second no matter how fast the link is.
//
//   So questions carry a number and answers quote it back. Which makes the
//   bookkeeping the correctness problem, and it has three sharp edges:
//
//   1. **A number that comes round again.** The counter is a thirty-two-bit
//      number and it wraps. If a very old question is still unanswered when its
//      number is reused, the next answer is matched to the wrong question — and
//      "here are the bytes you asked for" arrives against a request for
//      something else entirely.
//
//   2. **An answer arriving twice.** Handing the same answer to a waiting caller
//      twice does not merely confuse it; in Swift it stops the program. A
//      server repeating itself, or a bug here, must not be able to do that.
//
//   3. **The connection ending with questions outstanding.** Every caller still
//      waiting must be told. Otherwise they wait for ever, and a transfer that
//      simply stops is far harder to diagnose than one that fails.
// =============================================================================

import Foundation
import CloudMappedCore

/// Why a conversation could not continue.
public enum SFTPConversationError: Error, Sendable, CustomStringConvertible {
    case theConnectionEnded(String)
    case tooManyQuestionsAtOnce(Int)
    case theServerSaid(SFTPStatusCode, String)
    case theServerSaidSomethingUnreadable
    case theServerAnsweredADifferentQuestion

    public var description: String {
        switch self {
        case let .theConnectionEnded(why):
            "the connection to the server ended: \(why)"
        case let .tooManyQuestionsAtOnce(limit):
            "\(limit) questions are already waiting for an answer. Asking more would risk "
            + "reusing a number that is still in use, and an answer matched to the wrong "
            + "question is worse than a slow transfer."
        case let .theServerSaid(code, message):
            message.isEmpty ? "the server said \(code)" : "the server said \(code): \(message)"
        case .theServerSaidSomethingUnreadable:
            "the server sent a message that could not be read"
        case .theServerAnsweredADifferentQuestion:
            "the server's answer did not match the question it quoted"
        }
    }
}

/// Keeps track of which answer belongs to which question.
public actor SFTPConversation {

    /// How many questions may be outstanding at once.
    ///
    /// A bound rather than an unlimited queue, for two reasons. It stops the
    /// counter racing round to a number still in use, and it stops a server that
    /// has stopped answering from accumulating an unbounded pile of waiting
    /// callers.
    public static let mostQuestionsAtOnce = 1024

    private var nextNumber: UInt32 = 1
    private var waiting: [UInt32: CheckedContinuation<SFTPResponse, Error>] = [:]
    private var ended: Error?
    /// How the question actually gets sent. Supplied rather than built in, so
    /// this can be tested without a network.
    private let send: @Sendable ([UInt8]) async throws -> Void

    public init(send: @escaping @Sendable ([UInt8]) async throws -> Void) {
        self.send = send
    }

    public var questionsOutstanding: Int { waiting.count }
    public var hasEnded: Bool { ended != nil }

    /// Asks a question and waits for its answer.
    ///
    /// `build` is handed the number to use, because the number has to be inside
    /// the message and has to be the same one this waits on. Passing it in
    /// rather than letting a caller choose is what makes them impossible to get
    /// out of step.
    public func ask(_ build: (UInt32) -> [UInt8]) async throws -> SFTPResponse {
        if let ended { throw ended }
        // Asked BEFORE anything is sent. A caller that has already been
        // cancelled must not cause a request to reach the server — for a write
        // or a delete, that would change something nobody is waiting to hear
        // about. Cross-review R-010.
        try Task.checkCancellation()
        guard waiting.count < Self.mostQuestionsAtOnce else {
            throw SFTPConversationError.tooManyQuestionsAtOnce(Self.mostQuestionsAtOnce)
        }
        let number = try takeANumber()
        let message = build(number)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting[number] = continuation
                Task {
                    do {
                        try await send(message)
                    } catch {
                        // The question never left. Nothing will ever answer it,
                        // so the caller is told now rather than waiting for ever.
                        await self.abandon(number, because: error)
                    }
                }
            }
        } onCancel: {
            // WITHOUT THIS, CANCELLING LEAVES THE CALLER SUSPENDED FOR EVER and
            // its number occupied. Enough of those and every number is taken and
            // nothing can be asked at all. Cancelling a transfer must actually
            // stop it, not quietly wedge the connection.
            Task { await self.abandon(number, because: CancellationError()) }
        }
    }

    /// A number nothing else is currently waiting on.
    ///
    /// The counter wraps, and reusing a number that is still in flight would
    /// match the next answer to the wrong question — "here are the bytes you
    /// asked for" landing against a request for something else. So a number in
    /// use is skipped rather than taken.
    private func takeANumber() throws -> UInt32 {
        for _ in 0..<Self.mostQuestionsAtOnce + 1 {
            let candidate = nextNumber
            // Wraps deliberately, and skips zero — some servers treat zero
            // specially and it costs nothing to avoid it.
            nextNumber = nextNumber == UInt32.max ? 1 : nextNumber + 1
            if waiting[candidate] == nil { return candidate }
        }
        throw SFTPConversationError.tooManyQuestionsAtOnce(Self.mostQuestionsAtOnce)
    }

    /// Hands an answer to whoever asked.
    ///
    /// **Removed before it is handed over**, always. A caller resumed twice does
    /// not merely get confused; in Swift it stops the program — so a server that
    /// repeats itself, or a mistake here, must not be able to do it.
    public func deliver(_ response: SFTPResponse) {
        guard let number = response.requestID else { return }
        guard let continuation = waiting.removeValue(forKey: number) else {
            // An answer to a question nobody asked, or one already answered.
            // Ignored: there is nothing to do with it, and it is not a reason to
            // end a working connection.
            return
        }
        continuation.resume(returning: response)
    }

    /// Called when a message arrives that could not be read at all.
    ///
    /// A message that cannot be read cannot be matched to a question either, so
    /// there is no single caller to tell. It is the whole connection that is now
    /// suspect: after an unreadable message there is no way to know whether the
    /// stream is still aligned, and carrying on could match later answers to the
    /// wrong questions.
    public func somethingUnreadableArrived() {
        endEverything(because: SFTPConversationError.theServerSaidSomethingUnreadable)
    }

    /// Called when the connection goes away.
    ///
    /// Every caller still waiting is told. Otherwise they wait for ever, and a
    /// transfer that simply stops is far harder to work out than one that fails.
    public func connectionEnded(_ why: String) {
        endEverything(because: SFTPConversationError.theConnectionEnded(why))
    }

    private func endEverything(because error: Error) {
        if ended == nil { ended = error }
        let stranded = waiting
        waiting.removeAll()
        for (_, continuation) in stranded { continuation.resume(throwing: error) }
    }

    private func abandon(_ number: UInt32, because error: Error) {
        guard let continuation = waiting.removeValue(forKey: number) else { return }
        continuation.resume(throwing: error)
    }
}

// MARK: - Asking for one particular kind of answer

public extension SFTPConversation {

    /// Asks something whose only meaningful answer is "it worked" or a reason it
    /// did not.
    func askExpectingSuccess(_ build: (UInt32) -> [UInt8]) async throws {
        let response = try await ask(build)
        guard case let .status(_, code, message, _) = response else {
            throw SFTPConversationError.theServerAnsweredADifferentQuestion
        }
        guard code.isSuccess else {
            throw SFTPConversationError.theServerSaid(code, message)
        }
    }

    /// Asks something that should come back with a handle to something opened.
    func askForAHandle(_ build: (UInt32) -> [UInt8]) async throws -> [UInt8] {
        let response = try await ask(build)
        switch response {
        case let .handle(_, handle):
            return handle
        case let .status(_, code, message, _):
            throw SFTPConversationError.theServerSaid(code, message)
        default:
            throw SFTPConversationError.theServerAnsweredADifferentQuestion
        }
    }

    /// Asks for a block of a file.
    ///
    /// Returns `nil` at the end of the file. That is not a failure and treating
    /// it as one would turn every completed read into an error — which is the
    /// classic mistake with this protocol.
    func askForBytes(_ build: (UInt32) -> [UInt8]) async throws -> [UInt8]? {
        let response = try await ask(build)
        switch response {
        case let .data(_, bytes):
            return bytes
        case let .status(_, code, message, _):
            if code.meansThatIsEverything { return nil }
            throw SFTPConversationError.theServerSaid(code, message)
        default:
            throw SFTPConversationError.theServerAnsweredADifferentQuestion
        }
    }

    /// Asks for the next batch of a directory listing.
    ///
    /// Returns `nil` when there is no more, for the same reason as above.
    func askForNames(_ build: (UInt32) -> [UInt8]) async throws -> [SFTPDirectoryEntry]? {
        let response = try await ask(build)
        switch response {
        case let .names(_, entries):
            return entries
        case let .status(_, code, message, _):
            if code.meansThatIsEverything { return nil }
            throw SFTPConversationError.theServerSaid(code, message)
        default:
            throw SFTPConversationError.theServerAnsweredADifferentQuestion
        }
    }

    /// Asks about a file or folder.
    func askForAttributes(_ build: (UInt32) -> [UInt8]) async throws -> SFTPAttributes {
        let response = try await ask(build)
        switch response {
        case let .attributes(_, attributes):
            return attributes
        case let .status(_, code, message, _):
            throw SFTPConversationError.theServerSaid(code, message)
        default:
            throw SFTPConversationError.theServerAnsweredADifferentQuestion
        }
    }
}
