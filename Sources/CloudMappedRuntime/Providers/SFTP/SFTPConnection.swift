// =============================================================================
// CloudMapped — SFTPConnection.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   Opening a connection to a server and getting as far as being able to ask it
//   about files.
//
//   Four steps, in order, and each one can fail in a way worth telling somebody
//   apart from the others:
//
//     1. Reach the machine at all.
//     2. Establish that it is the machine we meant  — the host key check.
//     3. Prove who the user is                      — the sign-in.
//     4. Ask it to speak SFTP rather than run a command, and agree a version.
//
//   Step 4 is the one people forget exists. An SSH connection is not an SFTP
//   connection: a "subsystem" has to be requested on a channel, and a server can
//   perfectly well allow the sign-in and then refuse that — which is what a
//   shell-only account looks like, and which deserves a message saying so
//   rather than "connection failed".
//
// WHAT IS UNTESTED, SAID PLAINLY
//   Everything above this file has been driven against Apple's own SFTP server
//   on every test run. This file has NOT been run against a real SSH server —
//   there is none to run against here. What it does is plumbing between pieces
//   that are each tested; that is the best that can be said until there is an
//   account.
// =============================================================================

import Foundation
import NIOCore
import NIOPosix
import NIOSSH
import CloudMappedCore

/// Where a server is.
public struct SFTPEndpoint: Sendable, Hashable {
    public let host: String
    public let port: Int

    public init(host: String, port: Int = 22) {
        self.host = host
        self.port = port
    }
}

/// Why a connection could not be made.
///
/// Separate cases because they need completely different actions, and "could
/// not connect" sends people to check the wrong thing.
public enum SFTPConnectionProblem: Error, Sendable, CustomStringConvertible {
    case couldNotReachTheMachine(String)
    case theServerWillNotSpeakSFTP
    case theServerAgreedAVersionWeCannotUse(UInt32)
    case theServerDidNotFinishTheHandshake

    public var description: String {
        switch self {
        case let .couldNotReachTheMachine(why):
            "could not reach the server: \(why). Check the address and the port, and that "
            + "anything between you and it allows the connection."
        case .theServerWillNotSpeakSFTP:
            "this server accepted the sign-in but will not do file transfer. That usually "
            + "means the account is set up for a shell only, or the administrator has not "
            + "enabled the file-transfer subsystem."
        case let .theServerAgreedAVersionWeCannotUse(version):
            "this server speaks version \(version) of the file-transfer protocol, and "
            + "CloudMapped speaks version 3. Version 3 is what practically every server "
            + "offers, so this is unusual."
        case .theServerDidNotFinishTheHandshake:
            "the server accepted the connection and then stopped responding before the "
            + "file-transfer conversation could begin"
        }
    }
}

/// A live SFTP connection.
public actor SFTPConnection {

    public let endpoint: SFTPEndpoint
    public let conversation: SFTPConversation
    /// What the server said it can do beyond the basics. The one that matters is
    /// the replacing rename: without it, replacing a file means removing it
    /// first, which leaves a moment where the file exists nowhere.
    public let serverExtensions: [String]

    private let channel: Channel
    private let group: EventLoopGroup
    private let weOwnTheGroup: Bool

    private init(
        endpoint: SFTPEndpoint, conversation: SFTPConversation, serverExtensions: [String],
        channel: Channel, group: EventLoopGroup, weOwnTheGroup: Bool
    ) {
        self.endpoint = endpoint
        self.conversation = conversation
        self.serverExtensions = serverExtensions
        self.channel = channel
        self.group = group
        self.weOwnTheGroup = weOwnTheGroup
    }

    /// Whether the server offers the rename that replaces what is already there.
    ///
    /// Worth asking about explicitly, because the answer decides a real product
    /// behaviour. Without it, replacing a file means removing it and then
    /// renaming — a window in which the file exists nowhere at all, which §254
    /// says not to accept quietly.
    public var canReplaceOnRename: Bool {
        serverExtensions.contains("posix-rename@openssh.com")
    }

    /// Opens a connection, and does not return until it can actually be used.
    public static func open(
        to endpoint: SFTPEndpoint,
        as credentials: SFTPCredentials,
        trusting keys: SSHHostKeyStore,
        firstSighting: FirstSightingPolicy = .askFirst,
        group: EventLoopGroup? = nil,
        report: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> SFTPConnection {

        let weOwnTheGroup = group == nil
        let loops = group ?? MultiThreadedEventLoopGroup(numberOfThreads: 1)

        let identityCheck = SSHServerIdentityCheck(
            host: endpoint.host, port: endpoint.port, keys: keys,
            firstSighting: firstSighting,
            report: { verdict in report(verdict.description) })
        let signIn = SFTPSignIn(credentials: credentials, report: report)

        // ---- 1 and 2: reach it, and establish who it is ------------------
        let connection: Channel
        do {
            connection = try await ClientBootstrap(group: loops)
                .channelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        try channel.pipeline.syncOperations.addHandler(NIOSSHHandler(
                            role: .client(SSHClientConfiguration(
                                userAuthDelegate: signIn, serverAuthDelegate: identityCheck)),
                            allocator: channel.allocator,
                            inboundChildChannelInitializer: nil))
                    }
                }
                .connect(host: endpoint.host, port: endpoint.port)
                .get()
        } catch let problem as SFTPTrustError {
            if weOwnTheGroup { try? await loops.shutdownGracefully() }
            throw problem                       // the identity check's own words
        } catch let problem as SFTPSignInProblem {
            if weOwnTheGroup { try? await loops.shutdownGracefully() }
            throw problem
        } catch {
            if weOwnTheGroup { try? await loops.shutdownGracefully() }
            throw SFTPConnectionProblem.couldNotReachTheMachine("\(error)")
        }

        // ---- 4: ask it to speak SFTP -------------------------------------
        let arrived = InboundBytes()
        let child: Channel
        do {
            let handler = try await connection.pipeline.handler(type: NIOSSHHandler.self).get()
            child = try await withCheckedThrowingContinuation { continuation in
                let promise = connection.eventLoop.makePromise(of: Channel.self)
                promise.futureResult.whenComplete { continuation.resume(with: $0) }
                handler.createChannel(promise, channelType: .session) { channel, _ in
                    channel.eventLoop.makeCompletedFuture {
                        try channel.pipeline.syncOperations.addHandler(
                            SFTPBytesHandler(arrived: arrived))
                    }
                }
            }
            try await child.triggerUserOutboundEvent(
                SSHChannelRequestEvent.SubsystemRequest(subsystem: "sftp", wantReply: true)).get()
        } catch {
            try? await connection.close()
            if weOwnTheGroup { try? await loops.shutdownGracefully() }
            throw SFTPConnectionProblem.theServerWillNotSpeakSFTP
        }

        // Everything from here writes through the child channel.
        let conversation = SFTPConversation(send: { bytes in
            var buffer = child.allocator.buffer(capacity: bytes.count)
            buffer.writeBytes(bytes)
            try await child.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(buffer)))
        })
        await arrived.deliverTo(conversation)

        // ---- agree a version ---------------------------------------------
        let extensions: [String]
        do {
            var buffer = child.allocator.buffer(capacity: 16)
            buffer.writeBytes(SFTPRequest.initialise())
            try await child.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(buffer)))

            guard let hello = await arrived.waitForTheOpeningReply(within: 20) else {
                throw SFTPConnectionProblem.theServerDidNotFinishTheHandshake
            }
            guard case let .version(version, offered) = hello else {
                throw SFTPConnectionProblem.theServerDidNotFinishTheHandshake
            }
            // Version 3 is what we speak. A server agreeing to something else has
            // misunderstood, and carrying on would mean reading its messages with
            // the wrong rules.
            guard version == 3 else {
                throw SFTPConnectionProblem.theServerAgreedAVersionWeCannotUse(version)
            }
            extensions = offered.map(\.name)
        } catch {
            try? await child.close()
            try? await connection.close()
            if weOwnTheGroup { try? await loops.shutdownGracefully() }
            throw error
        }

        return SFTPConnection(
            endpoint: endpoint, conversation: conversation, serverExtensions: extensions,
            channel: child, group: loops, weOwnTheGroup: weOwnTheGroup)
    }

    /// Closes the connection, telling anybody still waiting.
    public func close() async {
        await conversation.connectionEnded("the connection was closed")
        try? await channel.close()
        if weOwnTheGroup { try? await group.shutdownGracefully() }
    }
}

/// Holds bytes arriving from the server until there is somewhere to put them.
///
/// The opening reply arrives before the conversation exists — there is nothing
/// to match it against, because the handshake carries no request number — so it
/// is handled separately rather than bent into the same machinery.
actor InboundBytes {
    private var framer = SFTPFramer()
    private var opening: SFTPResponse?
    private var conversation: SFTPConversation?
    private var streamIsBroken = false

    func accept(_ bytes: [UInt8]) async {
        guard !streamIsBroken else { return }
        guard let messages = framer.accept(bytes) else {
            // A length that cannot be real means there is no way to find where
            // the next message starts. Guessing would produce nonsense that
            // looks like data.
            streamIsBroken = true
            await conversation?.somethingUnreadableArrived()
            return
        }
        for message in messages {
            guard let response = SFTPResponseReader.read(kind: message.kind, body: message.body) else {
                streamIsBroken = true
                await conversation?.somethingUnreadableArrived()
                return
            }
            if case .version = response {
                opening = response
            } else if let conversation {
                await conversation.deliver(response)
            }
            // A numbered answer arriving before the conversation exists cannot
            // belong to anything, since nothing has been asked yet. Dropped
            // rather than kept, because keeping it would mean matching it to
            // whatever happens to be asked first.
        }
    }

    func deliverTo(_ conversation: SFTPConversation) { self.conversation = conversation }

    func connectionEnded(_ why: String) async {
        await conversation?.connectionEnded(why)
    }

    /// Waits for the reply to the opening handshake.
    func waitForTheOpeningReply(within seconds: TimeInterval) async -> SFTPResponse? {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if let opening { return opening }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return opening
    }
}

/// Moves bytes off the SSH channel and into the framer.
final class SFTPBytesHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData

    private let arrived: InboundBytes

    init(arrived: InboundBytes) { self.arrived = arrived }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let piece = unwrapInboundIn(data)
        // A server's own log goes down a separate stream. Feeding it into the
        // protocol would desynchronise everything after it.
        guard piece.type == .channel, case let .byteBuffer(buffer) = piece.data else { return }
        let bytes = Array(buffer.readableBytesView)
        let arrived = self.arrived
        Task { await arrived.accept(bytes) }
    }

    func channelInactive(context: ChannelHandlerContext) {
        let arrived = self.arrived
        Task { await arrived.connectionEnded("the server closed the connection") }
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        let arrived = self.arrived
        Task { await arrived.connectionEnded("\(error)") }
        context.close(promise: nil)
    }
}
