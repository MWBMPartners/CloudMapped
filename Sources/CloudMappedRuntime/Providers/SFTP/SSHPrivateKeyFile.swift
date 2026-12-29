// =============================================================================
// CloudMapped — SSHPrivateKeyFile.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   Reading the key file a user hands us — the thing usually called
//   `id_ed25519` — and turning it into something the SSH library can sign with.
//
// WHY IT HAS TO BE WRITTEN HERE
//   The SSH library takes a key. It does not read key FILES. And OpenSSH's key
//   file is not a plain key: it is a small container format of its own, with a
//   header, the matching public key, and the private part wrapped inside.
//
// THE MOST IMPORTANT THING IT DOES IS SAY NO CLEARLY
//   D-011 accepted that CloudMapped cannot use RSA keys. That decision came with
//   an obligation: when somebody's key turns out to be RSA, they must be told
//   THAT, in those words, at the moment they choose the file — not left with a
//   sign-in that fails for no stated reason and sends them to check their
//   password.
//
//   The same goes for a key with a passphrase on it, which is not supported yet
//   and which is a completely different problem from "wrong key".
//
//   A file we cannot use is not a mystery to be reported as a generic failure.
//   It is a specific thing, with a specific answer, and saying which is most of
//   what makes this usable.
//
// WHAT IT DELIBERATELY DOES NOT DO
//   It does not go looking in `~/.ssh`. Inside a sandbox that folder is the
//   application's own, not the user's, so there is nothing there to find — and
//   quietly reading a user's private keys because they happen to be readable is
//   not a thing to do without being asked. The user chooses a file.
// =============================================================================

import Foundation
import Crypto
import NIOSSH

/// Why a key file cannot be used.
///
/// Every case exists so that a person can be told something they can act on.
/// "Could not read the key" sends somebody to check their password; "this is an
/// RSA key and CloudMapped cannot use those" sends them to make a new one.
public enum SSHKeyFileProblem: Error, Sendable, Hashable, CustomStringConvertible {
    case notAnOpenSSHKeyFile
    case itIsAnRSAKey
    case itIsProtectedByAPassphrase
    case itIsAKindWeCannotUse(String)
    case theFileIsDamaged(String)
    case itHoldsSeveralKeys(Int)

    public var description: String {
        switch self {
        case .notAnOpenSSHKeyFile:
            "this does not look like an SSH key file. A key file begins with "
            + "\"-----BEGIN OPENSSH PRIVATE KEY-----\". If you picked a file ending in "
            + "\".pub\", that is the public half — the one to choose has no extension."
        case .itIsAnRSAKey:
            "this is an RSA key, and CloudMapped cannot use RSA keys. This is a known "
            + "limitation, not a fault with your key. To connect, make a key of a newer "
            + "kind with `ssh-keygen -t ed25519` and add its public half to the server's "
            + "authorised keys."
        case .itIsProtectedByAPassphrase:
            "this key has a passphrase on it, and CloudMapped cannot yet unlock one. "
            + "A key without a passphrase will work; so will making a copy without one, "
            + "though a key with no passphrase is only as safe as the machine holding it."
        case let .itIsAKindWeCannotUse(kind):
            "this is a \(kind) key, which CloudMapped cannot use. Ed25519 keys, and "
            + "ECDSA keys on the usual curves, both work."
        case let .theFileIsDamaged(detail):
            "this key file could not be read: \(detail). If it was copied or edited, "
            + "try the original."
        case let .itHoldsSeveralKeys(count):
            "this file holds \(count) keys. CloudMapped expects one, which is what "
            + "`ssh-keygen` produces."
        }
    }

    /// Whether the person needs to do something about the KEY, as opposed to
    /// something about the file being broken.
    public var isAboutTheKeyRatherThanTheFile: Bool {
        switch self {
        case .itIsAnRSAKey, .itIsProtectedByAPassphrase, .itIsAKindWeCannotUse: true
        case .notAnOpenSSHKeyFile, .theFileIsDamaged, .itHoldsSeveralKeys: false
        }
    }
}

/// Reads an OpenSSH private key file.
public enum SSHPrivateKeyFile {

    private static let beginning = "-----BEGIN OPENSSH PRIVATE KEY-----"
    private static let ending = "-----END OPENSSH PRIVATE KEY-----"
    private static let magic = Array("openssh-key-v1\u{0000}".utf8)

    /// Reads a key from the text of a file.
    public static func read(_ text: String) throws -> NIOSSHPrivateKey {
        guard text.utf8.count <= mostBytesInAKeyFile else {
            throw SSHKeyFileProblem.theFileIsDamaged(
                "this is far too large to be a key file")
        }
        guard let start = text.range(of: beginning), let end = text.range(of: ending),
              start.upperBound < end.lowerBound else {
            // Before anything else: is this actually one of the older formats,
            // which start differently? Saying which is far more useful than
            // "not a key file".
            if text.contains("-----BEGIN RSA PRIVATE KEY-----") {
                throw SSHKeyFileProblem.itIsAnRSAKey
            }
            if text.contains("PRIVATE KEY-----") {
                throw SSHKeyFileProblem.itIsAKindWeCannotUse("older-format")
            }
            throw SSHKeyFileProblem.notAnOpenSSHKeyFile
        }

        let armoured = text[start.upperBound..<end.lowerBound]
            .split(whereSeparator: \.isNewline)
            .joined()
        guard let container = Data(base64Encoded: armoured, options: .ignoreUnknownCharacters) else {
            throw SSHKeyFileProblem.theFileIsDamaged("the encoded part could not be decoded")
        }
        return try readContainer(Array(container))
    }

    /// Reads a key from a file on disk.
    ///
    /// The file's text is used and discarded; nothing is held afterwards. §255:
    /// a private key materialised in memory should exist for as short a time as
    /// possible, and never be written anywhere by us.
    /// The largest key file worth reading.
    ///
    /// A real one is well under two kilobytes. Anything approaching this is
    /// either the wrong file or an attempt to make us allocate — and the file is
    /// chosen by a person, who can pick anything at all, so the check belongs
    /// before the reading rather than after. Cross-review R-010.
    public static let mostBytesInAKeyFile = 256 * 1024

    public static func read(contentsOf url: URL) throws -> NIOSSHPrivateKey {
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size],
           let bytes = (size as? NSNumber)?.intValue, bytes > mostBytesInAKeyFile {
            throw SSHKeyFileProblem.theFileIsDamaged(
                "this file is \(bytes) bytes. A key file is well under two kilobytes, so this "
                + "is almost certainly not one.")
        }
        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw SSHKeyFileProblem.theFileIsDamaged("\(error)")
        }
        return try read(text)
    }

    /// The container: a header, the public half, and the private half wrapped up.
    private static func readContainer(_ bytes: [UInt8]) throws -> NIOSSHPrivateKey {
        guard bytes.count > magic.count, Array(bytes.prefix(magic.count)) == magic else {
            throw SSHKeyFileProblem.notAnOpenSSHKeyFile
        }
        var reader = SFTPReader(Array(bytes.dropFirst(magic.count)))

        guard let cipher = reader.readText(), let kdf = reader.readText(),
              let _ = reader.readBytes() else {
            throw SSHKeyFileProblem.theFileIsDamaged("the header is incomplete")
        }

        // "none" means the private half is in the clear. Anything else means a
        // passphrase, which is a specific answerable problem rather than a
        // failure to read.
        guard cipher == "none", kdf == "none" else {
            throw SSHKeyFileProblem.itIsProtectedByAPassphrase
        }

        guard let count = reader.readUInt32() else {
            throw SSHKeyFileProblem.theFileIsDamaged("the number of keys is missing")
        }
        guard count == 1 else { throw SSHKeyFileProblem.itHoldsSeveralKeys(Int(count)) }

        guard let standalonePublic = reader.readBytes() else {
            throw SSHKeyFileProblem.theFileIsDamaged("the public half is missing")
        }
        guard let privateHalf = reader.readBytes() else {
            throw SSHKeyFileProblem.theFileIsDamaged("the private half is missing")
        }
        let key = try readPrivateHalf(privateHalf)

        // THE FILE HOLDS THE PUBLIC HALF TWICE, and both copies must agree with
        // the key worked out from the secret.
        //
        // This third comparison is not belt and braces for its own sake. The
        // standalone copy is about a fifth of the file, and without checking it
        // an alteration anywhere in that fifth went completely unnoticed —
        // measured, by a test that alters one character at a time and counts.
        let workedOut = String(openSSHPublicKey: key.publicKey)
        let encoded = workedOut.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        guard let expected = Data(base64Encoded: encoded), Array(expected) == standalonePublic else {
            throw SSHKeyFileProblem.theFileIsDamaged(
                "the two copies of the public half in this file do not agree with the private "
                + "one, which means the file has been altered")
        }
        return key
    }

    private static func readPrivateHalf(_ bytes: [UInt8]) throws -> NIOSSHPrivateKey {
        var reader = SFTPReader(bytes)

        // Two numbers that must match. In an encrypted file they only match when
        // the passphrase was right, which is how a wrong passphrase is told
        // apart from a damaged file. Here they are a check that the parse is on
        // course at all.
        guard let first = reader.readUInt32(), let second = reader.readUInt32() else {
            throw SSHKeyFileProblem.theFileIsDamaged("the private half is truncated")
        }
        guard first == second else {
            throw SSHKeyFileProblem.theFileIsDamaged(
                "the two check values inside do not match, which usually means the file was "
                + "altered")
        }

        guard let kind = reader.readText() else {
            throw SSHKeyFileProblem.theFileIsDamaged("the key's kind is missing")
        }

        switch kind {
        case "ssh-ed25519":
            // The public half, then the private — where the private is the seed
            // followed by a copy of the public half, so only the first 32 bytes
            // are the secret.
            guard let statedPublic = reader.readBytes(), let secret = reader.readBytes() else {
                throw SSHKeyFileProblem.theFileIsDamaged("the key material is missing")
            }
            // EXACTLY 64: the 32-byte seed followed by a copy of the public
            // half. An earlier version accepted anything at least 32 long and
            // used the first 32, which meant a shortened or padded field passed
            // unnoticed. Cross-review R-010.
            guard secret.count == 64 else {
                throw SSHKeyFileProblem.theFileIsDamaged(
                    "the key material is \(secret.count) bytes and should be exactly 64")
            }
            guard reader.readBytes() != nil else {             // the comment
                throw SSHKeyFileProblem.theFileIsDamaged("the comment is missing")
            }
            guard paddingLooksRight(reader.readRemainder()) else {
                throw SSHKeyFileProblem.theFileIsDamaged(
                    "the padding at the end is wrong, which means the file has been altered")
            }
            let ed25519: Curve25519.Signing.PrivateKey
            do {
                ed25519 = try Curve25519.Signing.PrivateKey(
                    rawRepresentation: Data(secret.prefix(32)))
            } catch {
                throw SSHKeyFileProblem.theFileIsDamaged("\(error)")
            }
            // THE FILE CHECKS ITSELF, and it is worth using.
            //
            // The file carries the public half as well as the private one, so
            // the public half worked out from the secret must match the one
            // written down. If they differ, something in the file changed.
            //
            // Without this, an alteration inside the key material is completely
            // invisible: a different key is produced, the server refuses it, and
            // the user is told "permission denied" — which sends them to check
            // their password when the real problem is a damaged file. Found by
            // this file's own test, which noticed that fewer than half of
            // single-character alterations were being caught.
            // THE FILE HOLDS THE PUBLIC HALF THREE TIMES and all three are
            // compared: the standalone copy checked by the caller, the one
            // stated beside the secret, and the copy inside the secret itself.
            // The third was previously unchecked, so altering it went entirely
            // unnoticed — and a test claimed all three were compared, which was
            // not true. Cross-review R-010.
            let workedOut = Array(ed25519.publicKey.rawRepresentation)
            guard workedOut == statedPublic, workedOut == Array(secret.suffix(32)) else {
                throw SSHKeyFileProblem.theFileIsDamaged(
                    "the private and public halves inside this file do not agree, which means "
                    + "the file has been altered")
            }
            return NIOSSHPrivateKey(ed25519Key: ed25519)

        case "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521":
            guard let curve = reader.readText(), let statedPublic = reader.readBytes(),
                  let secret = reader.readBytes() else {
                throw SSHKeyFileProblem.theFileIsDamaged("the key material is missing")
            }
            // The kind and the curve must agree. A file saying one and carrying
            // the other has been tampered with, and choosing by the curve alone
            // would quietly hand back a key of a different size from the one the
            // file claims. Cross-review R-010.
            guard kind == "ecdsa-sha2-\(curve)" else {
                throw SSHKeyFileProblem.theFileIsDamaged(
                    "this file says it holds a \(kind) key but the curve inside it is "
                    + "\(curve), which do not match")
            }

            // A big number is written with a leading zero when its top bit is
            // set, so that it is not read as negative. Left in place it makes
            // the value one byte too long and the key is refused.
            //
            // The absence of that zero when the top bit IS set means the file
            // encodes a NEGATIVE number, which is not a valid private value.
            // Reading it as though it were positive accepts a malformed file.
            if let first = secret.first, first & 0x80 != 0 {
                throw SSHKeyFileProblem.theFileIsDamaged(
                    "the private value in this file is encoded as a negative number, which "
                    + "cannot be a key")
            }
            let trimmed = Array(secret.drop { $0 == 0 })
            guard reader.readBytes() != nil else {             // the comment
                throw SSHKeyFileProblem.theFileIsDamaged("the comment is missing")
            }
            guard paddingLooksRight(reader.readRemainder()) else {
                throw SSHKeyFileProblem.theFileIsDamaged(
                    "the padding at the end is wrong, which means the file has been altered")
            }
            // The same self-check as above: the point worked out from the
            // secret must match the one written in the file.
            do {
                switch curve {
                case "nistp256":
                    let key = try P256.Signing.PrivateKey(
                        rawRepresentation: Data(padded(trimmed, to: 32)))
                    try checkTheyAgree(Array(key.publicKey.x963Representation), statedPublic)
                    return NIOSSHPrivateKey(p256Key: key)
                case "nistp384":
                    let key = try P384.Signing.PrivateKey(
                        rawRepresentation: Data(padded(trimmed, to: 48)))
                    try checkTheyAgree(Array(key.publicKey.x963Representation), statedPublic)
                    return NIOSSHPrivateKey(p384Key: key)
                case "nistp521":
                    let key = try P521.Signing.PrivateKey(
                        rawRepresentation: Data(padded(trimmed, to: 66)))
                    try checkTheyAgree(Array(key.publicKey.x963Representation), statedPublic)
                    return NIOSSHPrivateKey(p521Key: key)
                default:
                    throw SSHKeyFileProblem.itIsAKindWeCannotUse("ECDSA on \(curve)")
                }
            } catch let problem as SSHKeyFileProblem {
                throw problem
            } catch {
                throw SSHKeyFileProblem.theFileIsDamaged("\(error)")
            }

        case "ssh-rsa", "rsa-sha2-256", "rsa-sha2-512":
            // THE CASE D-011 EXISTS FOR. Said plainly, at the moment the file is
            // chosen, with what to do about it.
            throw SSHKeyFileProblem.itIsAnRSAKey

        default:
            throw SSHKeyFileProblem.itIsAKindWeCannotUse(kind)
        }
    }

    private static func checkTheyAgree(_ workedOut: [UInt8], _ written: [UInt8]) throws {
        guard workedOut == written else {
            throw SSHKeyFileProblem.theFileIsDamaged(
                "the private and public halves inside this file do not agree, which means "
                + "the file has been altered")
        }
    }

    /// The format ends with padding bytes that count 1, 2, 3 and so on.
    ///
    /// Checking them is the only integrity the format offers over the tail of
    /// the blob — there is no signature or checksum over the whole thing for an
    /// unlocked key. It is not much, but not checking it means a file altered
    /// after the key material goes entirely unnoticed, and "this file has been
    /// changed" is worth saying when it can be said.
    static func paddingLooksRight(_ remainder: [UInt8]) -> Bool {
        // OpenSSH pads to a multiple of the cipher's block size, which is 8 for
        // an unlocked key, so there are never more than seven bytes here.
        guard remainder.count < 8 else { return false }
        for (offset, byte) in remainder.enumerated() where byte != UInt8(offset + 1) {
            return false
        }
        return true
    }

    /// A big number written with leading zeros removed has to be put back to its
    /// full width before it can be read as a key.
    private static func padded(_ bytes: [UInt8], to width: Int) -> [UInt8] {
        guard bytes.count < width else { return bytes }
        return Array(repeating: 0, count: width - bytes.count) + bytes
    }

    /// What kind of key a file holds, without unlocking anything.
    ///
    /// For telling somebody what they picked before they commit to it — which is
    /// what D-011 asks for: say it when the file is chosen, not when the sign-in
    /// fails.
    public static func describeWithoutUnlocking(_ text: String) -> String {
        do {
            _ = try read(text)
            return "a key CloudMapped can use"
        } catch let problem as SSHKeyFileProblem {
            return problem.description
        } catch {
            return "this key file could not be read"
        }
    }
}
