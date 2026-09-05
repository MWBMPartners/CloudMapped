// =============================================================================
// CloudMapped — SFTPMessages.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   The actual conversation SFTP has: the questions we can ask a server and the
//   answers it can give.
//
// WHICH VERSION, AND WHY IT MATTERS
//   Version 3. Not because it is the newest — it is not — but because it is what
//   servers actually speak. OpenSSH, which is most of the world's SFTP, offers
//   version 3 and nothing higher.
//
//   The specification is `draft-ietf-secsh-filexfer-02`, a draft that expired on
//   1 April 2002 and never became a standard. So interoperability is convention
//   rather than rule, and where servers differ the safe reading is the one that
//   assumes less.
//
// THE THINGS VERSION 3 DOES NOT GIVE YOU
//   Worth stating plainly, because two of them shape the whole provider:
//
//   - **No checksum of any kind.** Whether a file has changed can only be judged
//     from its size and the time it was last written, and that time is only
//     accurate to the second. Two edits within the same second, ending at the
//     same length, are indistinguishable.
//   - **No lasting identifier.** A file is addressed by its path, and §73
//     forbids treating a path as an identity — so, exactly as with S3, the
//     identity has to be CloudMapped's own.
//   - **No atomic replace.** Renaming onto an existing name fails rather than
//     replacing it, unless the server offers an extension that does. What to do
//     when it does not is a real decision, not a fallback to pick quietly.
// =============================================================================

import Foundation

/// The kinds of message, from the version-3 draft.
public enum SFTPMessageKind: UInt8, Sendable, Hashable, CaseIterable {
    // From us to the server.
    case initialise = 1
    case version = 2
    case openFile = 3
    case closeHandle = 4
    case read = 5
    case write = 6
    /// The draft calls this LSTAT. It does **not** follow a shortcut — it tells
    /// you about the shortcut itself. Number 7.
    ///
    /// The naming here is deliberately the opposite way round from the draft's,
    /// because "LSTAT" and "STAT" differ by one letter and the letter is easy to
    /// miss, while the difference decides whether a shortcut out of the user's
    /// folder gets followed (§75).
    case statByPathWithoutFollowingShortcuts = 7
    case statByHandle = 8
    case setAttributesByPath = 9
    case setAttributesByHandle = 10
    case openDirectory = 11
    case readDirectory = 12
    case removeFile = 13
    case makeDirectory = 14
    case removeDirectory = 15
    case resolvePath = 16
    /// The draft calls this STAT. It **does** follow a shortcut, and tells you
    /// about whatever is at the end of it. Number 17.
    case statByPathFollowingShortcuts = 17
    case rename = 18
    case readLink = 19
    case makeLink = 20

    // From the server to us.
    case status = 101
    case handle = 102
    case data = 103
    case names = 104
    case attributes = 105

    // Either way.
    case extended = 200
    case extendedReply = 201
}

/// What a server says went wrong, from the version-3 draft.
public enum SFTPStatusCode: UInt32, Sendable, Hashable {
    case ok = 0
    /// Not a failure. It means "that is everything" — the end of a file, or the
    /// end of a directory listing. Treating it as an error is a classic mistake
    /// and turns every complete listing into a failed one.
    case endOfFile = 1
    case noSuchFile = 2
    case permissionDenied = 3
    /// The draft's catch-all. A server that cannot be bothered to distinguish
    /// will send this for everything, so it carries very little information.
    case failure = 4
    case badMessage = 5
    case noConnection = 6
    case connectionLost = 7
    case operationUnsupported = 8

    public var isSuccess: Bool { self == .ok }
    public var meansThatIsEverything: Bool { self == .endOfFile }
}

/// What we want to do with a file we are opening.
public struct SFTPOpenFlags: OptionSet, Sendable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let read       = SFTPOpenFlags(rawValue: 0x0000_0001)
    public static let write      = SFTPOpenFlags(rawValue: 0x0000_0002)
    /// Every write goes to the end, whatever the position.
    public static let append     = SFTPOpenFlags(rawValue: 0x0000_0004)
    public static let create     = SFTPOpenFlags(rawValue: 0x0000_0008)
    /// Empty it if it already has anything in it.
    public static let truncate   = SFTPOpenFlags(rawValue: 0x0000_0010)
    /// Fail if it already exists. **The one that makes a create safe** — without
    /// it, creating a file quietly replaces whatever was there.
    public static let failIfItAlreadyExists = SFTPOpenFlags(rawValue: 0x0000_0020)
}

/// What a server tells us about a file.
///
/// Every field is optional, and that is the format's own doing: a flags word
/// says which are present. A server may report a size and nothing else, and
/// treating absence as zero would say a file is empty when nobody said so.
public struct SFTPAttributes: Sendable, Hashable {
    public var sizeInBytes: UInt64?
    public var ownerID: UInt32?
    public var groupID: UInt32?
    /// The POSIX mode. The high bits say what KIND of thing it is — a file, a
    /// folder, or a link — which is the only way version 3 tells you.
    public var permissions: UInt32?
    public var lastAccessed: UInt32?
    /// Accurate to the second, and no better. Two edits inside one second look
    /// identical, which is why this cannot be the only thing change detection
    /// leans on.
    public var lastModified: UInt32?
    /// Extra values a server chooses to send. The VALUE is bytes, not text —
    /// the format says nothing about its encoding, and reading it as text
    /// replaces anything unreadable, so writing it back sends something
    /// different from what arrived. Cross-review R-010.
    public var extended: [(name: String, value: [UInt8])]

    public init(
        sizeInBytes: UInt64? = nil, ownerID: UInt32? = nil, groupID: UInt32? = nil,
        permissions: UInt32? = nil, lastAccessed: UInt32? = nil, lastModified: UInt32? = nil,
        extended: [(name: String, value: [UInt8])] = []
    ) {
        self.sizeInBytes = sizeInBytes
        self.ownerID = ownerID
        self.groupID = groupID
        self.permissions = permissions
        self.lastAccessed = lastAccessed
        self.lastModified = lastModified
        self.extended = extended
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sizeInBytes == rhs.sizeInBytes && lhs.ownerID == rhs.ownerID
            && lhs.groupID == rhs.groupID && lhs.permissions == rhs.permissions
            && lhs.lastAccessed == rhs.lastAccessed && lhs.lastModified == rhs.lastModified
            && lhs.extended.map(\.name) == rhs.extended.map(\.name)
            && lhs.extended.map(\.value) == rhs.extended.map(\.value)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(sizeInBytes); hasher.combine(permissions); hasher.combine(lastModified)
    }

    private static let hasSize        : UInt32 = 0x0000_0001
    private static let hasOwnerAndGroup: UInt32 = 0x0000_0002
    private static let hasPermissions : UInt32 = 0x0000_0004
    private static let hasTimes       : UInt32 = 0x0000_0008
    private static let hasExtended    : UInt32 = 0x8000_0000

    // POSIX's way of saying what kind of thing something is: the top four bits
    // of the mode.
    private static let kindMask       : UInt32 = 0o170000
    private static let kindDirectory  : UInt32 = 0o040000
    private static let kindSymbolicLink: UInt32 = 0o120000
    private static let kindRegularFile: UInt32 = 0o100000

    /// Whether this is a folder. `nil` when the server did not say — which is
    /// different from "no", and acting on the difference matters: guessing "file"
    /// for a folder would try to read a directory as though it were content.
    public var isDirectory: Bool? {
        permissions.map { ($0 & Self.kindMask) == Self.kindDirectory }
    }

    /// Whether this is a shortcut to somewhere else.
    ///
    /// **The one CloudMapped's contract cannot yet express** (issue #66). A link
    /// reported as an ordinary file gets followed, and following one out of the
    /// area the user asked about is what §75 forbids.
    public var isSymbolicLink: Bool? {
        permissions.map { ($0 & Self.kindMask) == Self.kindSymbolicLink }
    }

    public var isRegularFile: Bool? {
        permissions.map { ($0 & Self.kindMask) == Self.kindRegularFile }
    }

    /// Whether the owner may run it. Version 3 carries this and CloudMapped's
    /// contract has nowhere to put it (issue #66), so an uploaded script arrives
    /// unable to run.
    public var isExecutableByOwner: Bool? {
        permissions.map { ($0 & 0o100) != 0 }
    }

    public func write(into writer: inout SFTPWriter) {
        var flags: UInt32 = 0
        if sizeInBytes != nil { flags |= Self.hasSize }
        if ownerID != nil && groupID != nil { flags |= Self.hasOwnerAndGroup }
        if permissions != nil { flags |= Self.hasPermissions }
        if lastAccessed != nil && lastModified != nil { flags |= Self.hasTimes }
        if !extended.isEmpty { flags |= Self.hasExtended }

        writer.writeUInt32(flags)
        if let sizeInBytes { writer.writeUInt64(sizeInBytes) }
        if let ownerID, let groupID { writer.writeUInt32(ownerID); writer.writeUInt32(groupID) }
        if let permissions { writer.writeUInt32(permissions) }
        if let lastAccessed, let lastModified {
            writer.writeUInt32(lastAccessed); writer.writeUInt32(lastModified)
        }
        if !extended.isEmpty {
            writer.writeUInt32(UInt32(extended.count))
            for pair in extended { writer.writeString(pair.name); writer.writeBytes(pair.value) }
        }
    }

    /// Reads attributes, refusing anything that does not add up.
    ///
    /// The owner-and-group pair and the two times each arrive together or not at
    /// all. A message claiming a pair and then ending is malformed, and reading
    /// it as "the first value and then whatever comes next" is how a parser
    /// starts producing plausible nonsense.
    public static func read(from reader: inout SFTPReader) -> SFTPAttributes? {
        guard let flags = reader.readUInt32() else { return nil }

        // A FLAG WE DO NOT KNOW MEANS FIELDS WE CANNOT SKIP.
        //
        // Every flag says "and then this many more bytes follow". An unknown one
        // means an unknown number of bytes, so everything after it is read at
        // the wrong offset — and inside a listing, those bytes get read as the
        // next filename. The draft calls an unsupported flag a protocol error
        // for exactly this reason, and ignoring it produces results that look
        // usable and are not. Cross-review R-010.
        let onesWeUnderstand = hasSize | hasOwnerAndGroup | hasPermissions | hasTimes | hasExtended
        guard flags & ~onesWeUnderstand == 0 else { return nil }

        var attributes = SFTPAttributes()

        if flags & hasSize != 0 {
            guard let size = reader.readUInt64() else { return nil }
            attributes.sizeInBytes = size
        }
        if flags & hasOwnerAndGroup != 0 {
            guard let owner = reader.readUInt32(), let group = reader.readUInt32() else {
                return nil
            }
            attributes.ownerID = owner
            attributes.groupID = group
        }
        if flags & hasPermissions != 0 {
            guard let mode = reader.readUInt32() else { return nil }
            attributes.permissions = mode
        }
        if flags & hasTimes != 0 {
            guard let accessed = reader.readUInt32(), let modified = reader.readUInt32() else {
                return nil
            }
            attributes.lastAccessed = accessed
            attributes.lastModified = modified
        }
        if flags & hasExtended != 0 {
            guard let count = reader.readUInt32() else { return nil }
            // A count is a promise about what follows, and a server can promise
            // anything. Bounded so a made-up figure cannot make this loop for a
            // very long time.
            guard count <= 4096 else { return nil }
            var pairs: [(name: String, value: [UInt8])] = []
            for _ in 0..<count {
                guard let name = reader.readText(), let value = reader.readBytes() else {
                    return nil
                }
                pairs.append((name, value))
            }
            attributes.extended = pairs
        }
        return attributes
    }
}

/// One entry in a directory listing.
public struct SFTPDirectoryEntry: Sendable, Hashable {
    /// The name on its own.
    public let filename: SFTPFilename
    /// A human-readable line, as `ls -l` would print it. Purely for display, and
    /// servers format it however they like.
    public let longName: String
    public let attributes: SFTPAttributes
}

/// What a server said back.
public enum SFTPResponse: Sendable {
    case status(requestID: UInt32, code: SFTPStatusCode, message: String, language: String)
    case handle(requestID: UInt32, handle: [UInt8])
    case data(requestID: UInt32, bytes: [UInt8])
    case names(requestID: UInt32, entries: [SFTPDirectoryEntry])
    case attributes(requestID: UInt32, attributes: SFTPAttributes)
    case version(version: UInt32, extensions: [(name: String, data: String)])
    case extendedReply(requestID: UInt32, payload: [UInt8])

    /// Which request this answers. A version message answers no request — it is
    /// the reply to the opening handshake, which carries no identifier.
    public var requestID: UInt32? {
        switch self {
        case let .status(id, _, _, _), let .handle(id, _), let .data(id, _),
             let .names(id, _), let .attributes(id, _), let .extendedReply(id, _):
            return id
        case .version:
            return nil
        }
    }
}

/// Turns a server's bytes into something meaningful.
public enum SFTPResponseReader {

    /// Reads one message.
    ///
    /// Returns `nil` for anything that does not add up. A message that cannot be
    /// read is not a message to guess at — the request it answers stays
    /// unanswered, which is a state the transfer machinery already knows how to
    /// handle, whereas a half-read answer is one it does not.
    public static func read(kind: UInt8, body: [UInt8]) -> SFTPResponse? {
        guard let messageKind = SFTPMessageKind(rawValue: kind) else { return nil }
        var reader = SFTPReader(body)

        switch messageKind {
        case .version:
            guard let version = reader.readUInt32() else { return nil }
            var extensions: [(name: String, data: String)] = []
            // Extensions run until the message ends; there is no count.
            while !reader.isFinished {
                guard let name = reader.readText(), let data = reader.readText() else {
                    return nil
                }
                extensions.append((name, data))
                if extensions.count > 256 { break }      // a server being silly
            }
            // A message that ran out part-way through an extension is broken,
            // not a message with fewer extensions.
            guard reader.isFinished else { return nil }
            return .version(version: version, extensions: extensions)

        case .status:
            guard let id = reader.readUInt32(), let raw = reader.readUInt32() else { return nil }
            // An unrecognised code is treated as the draft's catch-all rather
            // than refused, because a server inventing one is far more likely
            // than a corrupt message — and the alternative is discarding an
            // answer we do have.
            let code = SFTPStatusCode(rawValue: raw) ?? .failure

            // ABSENT AND MALFORMED ARE DIFFERENT THINGS.
            //
            // Version 3 says a message and a language always follow, and plenty
            // of servers omit them — so their absence is fine. But a field that
            // is PRESENT and unreadable, such as one claiming to be four
            // gigabytes long, is a broken message. An earlier version turned
            // both into an empty string, so a malformed reply was reported as a
            // successful operation. Cross-review R-010.
            var message = ""
            var language = ""
            if !reader.isFinished {
                guard let text = reader.readText() else { return nil }
                message = text
            }
            if !reader.isFinished {
                guard let text = reader.readText() else { return nil }
                language = text
            }
            guard reader.isFinished else { return nil }
            return .status(requestID: id, code: code, message: message, language: language)

        case .handle:
            guard let id = reader.readUInt32(), let handle = reader.readBytes(),
                  reader.isFinished else { return nil }
            return .handle(requestID: id, handle: handle)

        case .data:
            guard let id = reader.readUInt32(), let bytes = reader.readBytes(),
                  reader.isFinished else { return nil }
            return .data(requestID: id, bytes: bytes)

        case .attributes:
            guard let id = reader.readUInt32(),
                  let attributes = SFTPAttributes.read(from: &reader),
                  reader.isFinished else { return nil }
            return .attributes(requestID: id, attributes: attributes)

        case .names:
            guard let id = reader.readUInt32(), let count = reader.readUInt32() else { return nil }
            // A count is a promise about what follows. Bounded, so a made-up
            // figure cannot make this loop for a very long time — and checked
            // against what is actually there as it goes, so a short message
            // fails rather than producing a partial listing that looks whole.
            guard count <= 1_000_000 else { return nil }
            var entries: [SFTPDirectoryEntry] = []
            entries.reserveCapacity(Swift.min(Int(count), 4096))
            for _ in 0..<count {
                guard let name = reader.readFilename(),
                      let longName = reader.readText(),
                      let attributes = SFTPAttributes.read(from: &reader) else {
                    // A listing that ran out part-way is NOT a shorter listing.
                    // Returning what was read would silently hide the rest, and
                    // a sync acting on that could decide files had been deleted.
                    return nil
                }
                entries.append(SFTPDirectoryEntry(
                    filename: name, longName: longName, attributes: attributes))
            }
            // LEFTOVER BYTES MEAN THE COUNT DISAGREED WITH THE CONTENT.
            //
            // A message saying "one entry" and carrying two is not a message
            // with one entry — it is a message we have misread, and reporting
            // the first entry hides the second. In a listing that is a file
            // silently missing, which a sync could read as a deletion.
            // Cross-review R-010.
            guard reader.isFinished else { return nil }
            return .names(requestID: id, entries: entries)

        case .extendedReply:
            guard let id = reader.readUInt32() else { return nil }
            return .extendedReply(requestID: id, payload: reader.readRemainder())

        default:
            // A request kind arriving from a server, or something not in the
            // draft at all.
            return nil
        }
    }
}

/// Builds the messages we send.
public enum SFTPRequest {

    /// The opening handshake. Carries no request identifier, because there is
    /// nothing yet to identify it against.
    public static func initialise(version: UInt32 = 3) -> [UInt8] {
        var writer = SFTPWriter()
        writer.writeUInt32(version)
        return writer.framed(as: SFTPMessageKind.initialise.rawValue)
    }

    public static func openFile(
        id: UInt32, path: SFTPFilename, flags: SFTPOpenFlags,
        attributes: SFTPAttributes = SFTPAttributes()
    ) -> [UInt8] {
        var writer = SFTPWriter()
        writer.writeUInt32(id)
        writer.writeFilename(path)
        writer.writeUInt32(flags.rawValue)
        attributes.write(into: &writer)
        return writer.framed(as: SFTPMessageKind.openFile.rawValue)
    }

    public static func close(id: UInt32, handle: [UInt8]) -> [UInt8] {
        var writer = SFTPWriter()
        writer.writeUInt32(id)
        writer.writeBytes(handle)
        return writer.framed(as: SFTPMessageKind.closeHandle.rawValue)
    }

    /// Reads from a given position — which is what makes carrying on from where
    /// a transfer stopped natural here, rather than something bolted on.
    public static func read(id: UInt32, handle: [UInt8], offset: UInt64, length: UInt32) -> [UInt8] {
        var writer = SFTPWriter()
        writer.writeUInt32(id)
        writer.writeBytes(handle)
        writer.writeUInt64(offset)
        writer.writeUInt32(length)
        return writer.framed(as: SFTPMessageKind.read.rawValue)
    }

    /// Writes at a given position, for the same reason.
    public static func write(id: UInt32, handle: [UInt8], offset: UInt64, bytes: [UInt8]) -> [UInt8] {
        var writer = SFTPWriter()
        writer.writeUInt32(id)
        writer.writeBytes(handle)
        writer.writeUInt64(offset)
        writer.writeBytes(bytes)
        return writer.framed(as: SFTPMessageKind.write.rawValue)
    }

    public static func openDirectory(id: UInt32, path: SFTPFilename) -> [UInt8] {
        var writer = SFTPWriter()
        writer.writeUInt32(id)
        writer.writeFilename(path)
        return writer.framed(as: SFTPMessageKind.openDirectory.rawValue)
    }

    public static func readDirectory(id: UInt32, handle: [UInt8]) -> [UInt8] {
        var writer = SFTPWriter()
        writer.writeUInt32(id)
        writer.writeBytes(handle)
        return writer.framed(as: SFTPMessageKind.readDirectory.rawValue)
    }

    public static func remove(id: UInt32, path: SFTPFilename) -> [UInt8] {
        var writer = SFTPWriter()
        writer.writeUInt32(id)
        writer.writeFilename(path)
        return writer.framed(as: SFTPMessageKind.removeFile.rawValue)
    }

    public static func makeDirectory(
        id: UInt32, path: SFTPFilename, attributes: SFTPAttributes = SFTPAttributes()
    ) -> [UInt8] {
        var writer = SFTPWriter()
        writer.writeUInt32(id)
        writer.writeFilename(path)
        attributes.write(into: &writer)
        return writer.framed(as: SFTPMessageKind.makeDirectory.rawValue)
    }

    public static func removeDirectory(id: UInt32, path: SFTPFilename) -> [UInt8] {
        var writer = SFTPWriter()
        writer.writeUInt32(id)
        writer.writeFilename(path)
        return writer.framed(as: SFTPMessageKind.removeDirectory.rawValue)
    }

    /// Asks about a path, following a shortcut if it is one.
    public static func statFollowingLinks(id: UInt32, path: SFTPFilename) -> [UInt8] {
        var writer = SFTPWriter()
        writer.writeUInt32(id)
        writer.writeFilename(path)
        return writer.framed(as: SFTPMessageKind.statByPathFollowingShortcuts.rawValue)
    }

    /// Asks about a path WITHOUT following a shortcut — so a shortcut is
    /// reported as a shortcut rather than as whatever it points at.
    ///
    /// This is the one to use when listing or examining, because following is a
    /// decision and §75 says it is not automatically the right one.
    public static func statWithoutFollowingLinks(id: UInt32, path: SFTPFilename) -> [UInt8] {
        var writer = SFTPWriter()
        writer.writeUInt32(id)
        writer.writeFilename(path)
        return writer.framed(as: SFTPMessageKind.statByPathWithoutFollowingShortcuts.rawValue)
    }

    public static func statByHandle(id: UInt32, handle: [UInt8]) -> [UInt8] {
        var writer = SFTPWriter()
        writer.writeUInt32(id)
        writer.writeBytes(handle)
        return writer.framed(as: SFTPMessageKind.statByHandle.rawValue)
    }

    /// Renames. In version 3 this FAILS if the new name is already taken, rather
    /// than replacing it — which is inconvenient and is also the safe behaviour.
    public static func rename(id: UInt32, from: SFTPFilename, to: SFTPFilename) -> [UInt8] {
        var writer = SFTPWriter()
        writer.writeUInt32(id)
        writer.writeFilename(from)
        writer.writeFilename(to)
        return writer.framed(as: SFTPMessageKind.rename.rawValue)
    }

    /// OpenSSH's replacing rename, which most servers offer and the draft does
    /// not have. Where it is missing, replacing a file means removing it first —
    /// a window in which the file exists nowhere, which §254 says not to accept
    /// quietly.
    public static func renameReplacingOpenSSH(
        id: UInt32, from: SFTPFilename, to: SFTPFilename
    ) -> [UInt8] {
        var writer = SFTPWriter()
        writer.writeUInt32(id)
        writer.writeString("posix-rename@openssh.com")
        writer.writeFilename(from)
        writer.writeFilename(to)
        return writer.framed(as: SFTPMessageKind.extended.rawValue)
    }

    /// Turns a path into its full, unambiguous form.
    public static func resolvePath(id: UInt32, path: SFTPFilename) -> [UInt8] {
        var writer = SFTPWriter()
        writer.writeUInt32(id)
        writer.writeFilename(path)
        return writer.framed(as: SFTPMessageKind.resolvePath.rawValue)
    }

    public static func readLink(id: UInt32, path: SFTPFilename) -> [UInt8] {
        var writer = SFTPWriter()
        writer.writeUInt32(id)
        writer.writeFilename(path)
        return writer.framed(as: SFTPMessageKind.readLink.rawValue)
    }

    public static func setAttributes(
        id: UInt32, path: SFTPFilename, attributes: SFTPAttributes
    ) -> [UInt8] {
        var writer = SFTPWriter()
        writer.writeUInt32(id)
        writer.writeFilename(path)
        attributes.write(into: &writer)
        return writer.framed(as: SFTPMessageKind.setAttributesByPath.rawValue)
    }
}
