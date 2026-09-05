// =============================================================================
// CloudMapped — SFTPConfinement.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   The thing that keeps every SFTP operation inside the one folder the user
//   chose, and the honest account of what that can and cannot promise.
//
// WHY IT EXISTS — A REAL ESCAPE, DEMONSTRATED
//   The provider used to decide "is this inside the chosen folder?" by looking
//   at the text of the path: does it start with the folder, is there a proper
//   separator after it, does it ever step back up with "..". That check is
//   necessary and it is not sufficient, and cross-model review R-011 proved it
//   against Apple's own SFTP server rather than by argument.
//
//   A shortcut — a symlink — is a name that stands for somewhere else. If any
//   part of a path is a shortcut, the text reads as inside the folder and the
//   server ends up somewhere else entirely. With a chosen folder of `/chosen`,
//   a shortcut at `/chosen/link` pointing at `/outside` makes
//   `/chosen/link/secret` pass every text check and read `/outside/secret`.
//
//   The provider did look for shortcuts, using the form of the question that
//   does not follow them. But that form only declines to follow the LAST part
//   of the path. Every part before it is followed as a matter of course. On
//   macOS, `/etc` is a shortcut to `/private/etc`, and asking about
//   `/etc/hosts` without following shortcuts succeeds — because the shortcut
//   being followed is `/etc`, not `hosts`.
//
// WHAT THIS DOES INSTEAD
//   It asks the server where a path actually lands. The protocol has a request
//   for exactly that: "resolve this path for me" (REALPATH). The chosen folder
//   is resolved once when first needed. Before anything is touched, the folder
//   holding it is resolved too, and the answer — not the text — is what gets
//   checked against the chosen folder.
//
// WHAT THIS STILL CANNOT PROMISE, SAID PLAINLY
//   Between asking where a path lands and acting on it, a server that wants to
//   can move a shortcut so the answer stops being true. Version 3 of the
//   protocol has no way to open a path and refuse to follow shortcuts in the
//   same breath, and no way to act relative to a folder already opened. So the
//   gap cannot be closed from this side; it can only be made small.
//
//   That means: this stops a path escaping by accident, and it stops a server
//   that merely HAS shortcuts pointing outside. It does not stop a server that
//   is actively working against the person using it, and no SFTP client can.
//   A server you do not trust should not be given a folder you care about.
//   Tracked as issue #71.
//
//   One consequence worth stating: a shortcut INSIDE the chosen folder pointing
//   somewhere else inside it is allowed, and the same file is then reachable by
//   two names with two different identities. That is a real wart. It is
//   preferred to the alternative, which was refusing every legitimate shortcut.
// =============================================================================

import Foundation
import CloudMappedCore

/// Keeps every operation inside the folder the user chose, by asking the server
/// where paths actually land rather than trusting how they read.
actor SFTPConfinement {

    private let talk: SFTPConversation
    /// The chosen folder as the user gave it.
    private let chosen: SFTPFilename
    /// The chosen folder as the SERVER says it really is. Worked out once.
    private var settledRoot: SFTPFilename?

    init(talk: SFTPConversation, chosen: SFTPFilename) {
        self.talk = talk
        self.chosen = chosen
    }

    /// The chosen folder, resolved by the server, worked out once and kept.
    ///
    /// Kept rather than re-asked because it is the fixed point everything else
    /// is measured against. If it moved under us, every check would shift with
    /// it and mean nothing.
    func root() async throws -> SFTPFilename {
        if let settledRoot { return settledRoot }
        let resolved = try await resolve(chosen)
        settledRoot = resolved
        return resolved
    }

    /// The space of paths under the resolved chosen folder.
    func space() async throws -> SFTPPathSpace {
        SFTPPathSpace(root: try await root())
    }

    /// Checks that acting on `path` really acts inside the chosen folder.
    ///
    /// Throws `ProviderError.permissionDenied` if it does not — refusing rather
    /// than reporting "not found", because "I will not ask that question" and
    /// "I asked and there was nothing there" are different answers and a caller
    /// that confuses them may go on to create something in the wrong place.
    ///
    /// - Returns: the path to use, which is the one passed in. The resolved form
    ///   is deliberately NOT substituted: it would give the same file two
    ///   identities depending on which name reached it first.
    @discardableResult
    func check(_ path: SFTPFilename) async throws -> SFTPFilename {
        let space = try await space()

        // The cheap check first. It rejects the obvious — a different folder
        // entirely, a name that merely starts the same way, anything stepping
        // back up with "..". Doing it first also means a path that is nowhere
        // near the chosen folder never becomes a request to the server.
        guard space.isInside(path) else { throw ProviderError.permissionDenied }

        // The chosen folder itself needs nothing further: it IS the resolved
        // answer, worked out above.
        if space.isTheSamePlace(path, as: space.root) { return path }

        // Then the real check. The folder holding this path is resolved by the
        // server, and where it ACTUALLY is decides the matter.
        //
        // Only the holding folder is resolved, not the whole path. Resolving the
        // whole path would follow a shortcut at the end — and a shortcut at the
        // end is a thing we may legitimately want to look at, describe, or
        // delete AS a shortcut, without ever following it.
        guard let parent = space.parent(of: path) else {
            throw ProviderError.permissionDenied
        }
        let settledParent = try await resolve(parent)
        guard space.isInside(settledParent) else {
            throw ProviderError.permissionDenied
        }
        return path
    }

    /// Checks a path, and additionally refuses it if it is a shortcut.
    ///
    /// Used where following one would move real bytes to or from somewhere the
    /// user did not choose — reading a file, writing one, renaming one. Looking
    /// at a shortcut is fine; acting through it is not.
    func checkAndRefuseAShortcut(_ path: SFTPFilename) async throws -> SFTPFilename {
        let checked = try await check(path)
        let attributes: SFTPAttributes
        do {
            attributes = try await talk.askForAttributes {
                SFTPRequest.statWithoutFollowingLinks(id: $0, path: checked)
            }
        } catch let problem as SFTPConversationError {
            // Nothing there is not a shortcut. Anything else is not our
            // question to answer here — it is passed on as it stands.
            if case let .theServerSaid(code, _) = problem, code == .noSuchFile { return checked }
            throw problem
        }
        if attributes.isSymbolicLink == true {
            // Where it points is not checked and then allowed, because between
            // checking and using it the answer can change. A shortcut is simply
            // not acted through.
            throw ProviderError.permissionDenied
        }
        return checked
    }

    /// Asks the server where a path actually is.
    private func resolve(_ path: SFTPFilename) async throws -> SFTPFilename {
        let answer: SFTPResponse
        do {
            answer = try await talk.ask { SFTPRequest.resolvePath(id: $0, path: path) }
        } catch let problem as SFTPConversationError {
            if case let .theServerSaid(code, _) = problem, code == .noSuchFile {
                throw ProviderError.notFound(RemoteItemID(path.addressableForm))
            }
            throw ProviderError.permissionDenied
        }
        guard case let .names(_, entries) = answer, let first = entries.first else {
            // A server that will not say where a path is gets a refusal, not the
            // benefit of the doubt. This is the whole check; skipping it when
            // the answer is awkward would skip it exactly when it matters.
            throw ProviderError.permissionDenied
        }
        return first.filename
    }
}
