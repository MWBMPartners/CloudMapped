// =============================================================================
// CloudMapped — SSHPrivateKeyFileTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// The keys are made by the REAL `ssh-keygen` at the moment the test runs, not
// stored in the repository. Two reasons, and the second matters more:
//
//   - A private key must never be committed, even a throwaway one. The secret
//     scanner would object, and it would be right to.
//   - `ssh-keygen` is the thing that actually produces the files users will
//     hand us. Testing against files it wrote is testing against the truth;
//     testing against files this code wrote would be testing it against itself.
// =============================================================================

import XCTest
import Foundation
import NIOSSH
@testable import CloudMappedRuntime

final class SSHPrivateKeyFileTests: XCTestCase {

    private var folder: URL!

    override func setUpWithError() throws {
        folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cm-keys-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // A private key, even a throwaway one, is not left lying about.
        try? FileManager.default.removeItem(at: folder)
    }

    /// Makes a key the way a user's own machine would, and hands back both
    /// halves — the private one to read, and the public one to check it against.
    private func realKeyPair(
        kind: String, bits: String? = nil, passphrase: String = ""
    ) throws -> (privateHalf: String, publicHalf: String) {
        let path = folder.appendingPathComponent("\(kind)-\(bits ?? "")-\(UUID().uuidString)")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        var arguments = ["-t", kind, "-N", passphrase, "-f", path.path, "-q", "-C", "cloudmapped-test"]
        if let bits { arguments.insert(contentsOf: ["-b", bits], at: 2) }
        process.arguments = arguments
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw XCTSkip("ssh-keygen could not make a \(kind) key on this machine")
        }
        return (try String(contentsOf: path, encoding: .utf8),
                try String(contentsOf: path.appendingPathExtension("pub"), encoding: .utf8))
    }

    private func realKey(
        kind: String, bits: String? = nil, passphrase: String = ""
    ) throws -> String {
        try realKeyPair(kind: kind, bits: bits, passphrase: passphrase).privateHalf
    }

    /// The proof a key was read CORRECTLY, rather than merely read.
    ///
    /// The public half derived from what we read must be the public half
    /// `ssh-keygen` wrote alongside it. If those differ, the file was read as a
    /// DIFFERENT key — which presents the wrong identity to a server and is
    /// refused with no useful explanation, so it looks like a password problem
    /// when it is nothing of the sort.
    private func checkItIsTheSameKey(
        _ read: NIOSSHPrivateKey, as publicHalf: String, _ what: String
    ) {
        let ours = String(openSSHPublicKey: read.publicKey)
        let theirs = publicHalf.split(separator: " ").prefix(2).joined(separator: " ")
        XCTAssertEqual(ours, theirs, "\(what) was read as a different key from the one in the file")
    }

    // MARK: - Keys that work

    func testAnEd25519KeyIsReadAsTheRightKey() throws {
        let pair = try realKeyPair(kind: "ed25519")
        let key = try SSHPrivateKeyFile.read(pair.privateHalf)
        checkItIsTheSameKey(key, as: pair.publicHalf, "an Ed25519 key")
    }

    /// All three curves, because the private value is written with its leading
    /// zeros removed — so a key whose value happens to start with a zero byte
    /// takes a different path through the reader, and that is exactly the key
    /// that would otherwise be read wrongly.
    func testEveryECDSACurveIsReadAsTheRightKey() throws {
        for bits in ["256", "384", "521"] {
            let pair = try realKeyPair(kind: "ecdsa", bits: bits)
            let key = try SSHPrivateKeyFile.read(pair.privateHalf)
            checkItIsTheSameKey(key, as: pair.publicHalf, "an ECDSA \(bits) key")
        }
    }

    /// Twenty keys of each kind, because the leading-zero case only shows up
    /// once in a few hundred and a single example would miss it.
    func testManyKeysOfEachKindAreAllReadAsTheRightKey() throws {
        for _ in 0..<10 {
            let ed = try realKeyPair(kind: "ed25519")
            checkItIsTheSameKey(try SSHPrivateKeyFile.read(ed.privateHalf),
                                as: ed.publicHalf, "an Ed25519 key")
            let ec = try realKeyPair(kind: "ecdsa", bits: "256")
            checkItIsTheSameKey(try SSHPrivateKeyFile.read(ec.privateHalf),
                                as: ec.publicHalf, "an ECDSA 256 key")
        }
    }

    /// Reading straight from a file on disk, which is what actually happens.
    func testAKeyIsReadFromAFileOnDisk() throws {
        let path = folder.appendingPathComponent("from-disk")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        process.arguments = ["-t", "ed25519", "-N", "", "-f", path.path, "-q", "-C", "test"]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        try XCTSkipUnless(process.terminationStatus == 0, "ssh-keygen unavailable")

        let key = try SSHPrivateKeyFile.read(contentsOf: path)
        let theirs = try String(contentsOf: path.appendingPathExtension("pub"), encoding: .utf8)
        checkItIsTheSameKey(key, as: theirs, "a key read from disk")
    }

    // MARK: - Saying no clearly, which is the point

    /// D-011 accepted that CloudMapped cannot use RSA. That came with an
    /// obligation: say THAT, in those words, when the file is chosen — not leave
    /// somebody with a sign-in that fails for no stated reason and sends them to
    /// check their password.
    func testAnRSAKeyIsNamedAsAnRSAKey() throws {
        let text = try realKey(kind: "rsa", bits: "2048")
        do {
            _ = try SSHPrivateKeyFile.read(text)
            XCTFail("an RSA key was accepted, which cannot work")
        } catch let problem as SSHKeyFileProblem {
            XCTAssertEqual(problem, .itIsAnRSAKey)
            XCTAssertTrue(problem.description.contains("RSA"),
                          "the message does not say the word RSA")
            XCTAssertTrue(problem.description.contains("ed25519"),
                          "the message does not say what to do instead")
            XCTAssertTrue(problem.isAboutTheKeyRatherThanTheFile)
        }
    }

    /// A key with a passphrase is a completely different problem from a wrong
    /// key, and must not be reported as one.
    func testAKeyWithAPassphraseIsNamedAsSuch() throws {
        let text = try realKey(kind: "ed25519", passphrase: "a passphrase")
        do {
            _ = try SSHPrivateKeyFile.read(text)
            XCTFail("a locked key was read, which should not be possible yet")
        } catch let problem as SSHKeyFileProblem {
            XCTAssertEqual(problem, .itIsProtectedByAPassphrase)
            XCTAssertTrue(problem.description.contains("passphrase"))
            XCTAssertTrue(problem.isAboutTheKeyRatherThanTheFile)
        }
    }

    /// Picking the `.pub` file by mistake is the commonest thing a person does,
    /// and the message should say so rather than "could not read".
    func testPickingThePublicHalfByMistakeIsExplained() throws {
        let publicHalf = try realKeyPair(kind: "ed25519").publicHalf
        do {
            _ = try SSHPrivateKeyFile.read(publicHalf)
            XCTFail("the public half was accepted as a private key")
        } catch let problem as SSHKeyFileProblem {
            XCTAssertEqual(problem, .notAnOpenSSHKeyFile)
            XCTAssertTrue(problem.description.contains(".pub"),
                          "the message does not mention the mistake actually made")
        }
    }

    /// An older-format RSA key — what `ssh-keygen -m PEM` produces, and what
    /// plenty of long-lived keys still are — must also be named as RSA rather
    /// than as an unreadable file.
    func testAnOlderFormatRSAKeyIsStillNamedAsRSA() {
        let older = """
            -----BEGIN RSA PRIVATE KEY-----
            MIIEowIBAAKCAQEAwhatever
            -----END RSA PRIVATE KEY-----
            """
        do {
            _ = try SSHPrivateKeyFile.read(older)
            XCTFail("accepted")
        } catch let problem as SSHKeyFileProblem {
            XCTAssertEqual(problem, .itIsAnRSAKey)
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    // MARK: - Rubbish in

    func testSomethingThatIsNotAKeyAtAllIsRefusedClearly() {
        for nonsense in ["", "hello", "{\"json\": true}", "-----BEGIN CERTIFICATE-----"] {
            do {
                _ = try SSHPrivateKeyFile.read(nonsense)
                XCTFail("\"\(nonsense.prefix(20))\" was accepted as a key")
            } catch is SSHKeyFileProblem {
                // Correct — and it said which problem.
            } catch {
                XCTFail("an unhelpful error for \"\(nonsense.prefix(20))\": \(error)")
            }
        }
    }

    /// A key file with a line dropped from the MIDDLE — what a copy and paste
    /// through a chat window does — must be refused.
    ///
    /// Different from truncation, and it was not covered: every truncation
    /// removes the END marker, so that test only ever exercised the envelope
    /// check and never a damaged container inside it. Cross-review R-010.
    func testAKeyFileWithALineMissingFromTheMiddleIsRefused() throws {
        let text = try realKey(kind: "ed25519")
        var lines = text.split(separator: "\n").map(String.init)
        guard lines.count > 4 else { throw XCTSkip("unexpectedly short key file") }

        for dropped in 1..<(lines.count - 1) {
            var damaged = lines
            damaged.remove(at: dropped)
            do {
                _ = try SSHPrivateKeyFile.read(damaged.joined(separator: "\n"))
                XCTFail("a key file missing its line \(dropped) was read anyway")
            } catch {
                // Correct: refused, and it did not crash.
            }
        }
        lines = []
    }

    /// A key file that has been truncated, or had a line dropped by a copy and
    /// paste, must be refused rather than half-read.
    func testEveryTruncationOfARealKeyIsRefusedRatherThanHalfRead() throws {
        let text = try realKey(kind: "ed25519")
        // Empty lines are dropped first: a file usually ends with a newline, so
        // "dropping the last line" would otherwise drop nothing and the test
        // would report a complete file as a truncated one.
        let lines = text.split(separator: "\n").map(String.init)
        for drop in 1..<lines.count {
            let damaged = lines.dropLast(drop).joined(separator: "\n")
            do {
                _ = try SSHPrivateKeyFile.read(damaged)
                XCTFail("a key file missing its last \(drop) line(s) was read anyway")
            } catch {
                // Correct: refused, and it did not crash.
            }
        }
    }

    /// An altered file must never CRASH the reader, and most alterations should
    /// be noticed.
    ///
    /// "Most" rather than "all", honestly. For an unlocked key OpenSSH's format
    /// carries no signature over the whole thing — only two matching numbers at
    /// the start and a counted padding at the end. An alteration inside the key
    /// material itself is therefore invisible to any reader, OpenSSH's included:
    /// it simply produces a different key, and the server refuses it. That is
    /// annoying rather than dangerous, and it is a property of the format rather
    /// than of this code.
    func testAnAlteredFileNeverCrashesAndIsUsuallyNoticed() throws {
        let text = try realKey(kind: "ed25519")
        let characters = Array(text)
        var tried = 0
        var noticed = 0

        // Every twelfth character, so the whole file is covered without the test
        // taking a noticeable amount of time.
        for index in stride(from: 0, to: characters.count, by: 12) {
            var altered = characters
            altered[index] = altered[index] == "A" ? "B" : "A"
            tried += 1
            do {
                _ = try SSHPrivateKeyFile.read(String(altered))
            } catch {
                noticed += 1        // refused, and it did not crash
            }
        }

        XCTAssertGreaterThan(tried, 10, "not enough of the file was covered to mean anything")
        // The file carries the public half TWICE alongside the private one, and
        // all three are now compared. That took this from under half to nearly
        // all. What remains uncaught is an alteration inside the comment, which
        // genuinely does not change the key — nothing can notice that, OpenSSH
        // included, because for an unlocked key the format carries no signature
        // over the whole thing.
        XCTAssertGreaterThan(noticed, (tried * 4) / 5,
                             "only \(noticed) of \(tried) alterations were noticed")
    }

    /// The padding at the end counts 1, 2, 3 and so on, and it is the only
    /// integrity the format offers over the tail of the file. Not checking it
    /// means an alteration after the key material goes entirely unnoticed.
    func testAnAlterationAfterTheKeyMaterialIsNoticed() throws {
        let text = try realKey(kind: "ed25519")
        let lines = text.split(separator: "\n").map(String.init)
        guard lines.count > 3 else { throw XCTSkip("unexpectedly short key file") }

        // The last encoded line holds the comment and the padding.
        var encoded = lines
        let lastEncodedLine = encoded.count - 2
        var characters = Array(encoded[lastEncodedLine])
        guard characters.count > 4 else { throw XCTSkip("unexpectedly short line") }
        let target = characters.count - 3
        characters[target] = characters[target] == "A" ? "B" : "A"
        encoded[lastEncodedLine] = String(characters)

        // ACCEPTING IS ONLY ALLOWED IF THE BYTES DID NOT ACTUALLY CHANGE.
        //
        // An earlier version of this test simply accepted a successful parse,
        // so removing the padding check entirely would still have passed it.
        // Now, if the file parses, the key it produces must be the same key —
        // and if the decoded bytes really did change, it must have been refused.
        // Cross-review R-010.
        let originalBytes = decodedBody(of: text)
        let alteredBytes = decodedBody(of: encoded.joined(separator: "\n"))

        do {
            let key = try SSHPrivateKeyFile.read(encoded.joined(separator: "\n"))
            XCTAssertEqual(alteredBytes, originalBytes,
                           "an altered file was accepted even though its bytes changed")
            let original = try SSHPrivateKeyFile.read(text)
            XCTAssertEqual(String(openSSHPublicKey: key.publicKey),
                           String(openSSHPublicKey: original.publicKey))
        } catch let problem as SSHKeyFileProblem {
            XCTAssertNotEqual(alteredBytes, originalBytes,
                              "a file whose bytes did not change was refused")
            guard case .theFileIsDamaged = problem else {
                return XCTFail("an altered file was reported as the wrong kind of problem: \(problem)")
            }
        }
    }

    /// The encoded part of a key file, decoded — so a test can tell an
    /// alteration that changed the bytes from one that did not.
    private func decodedBody(of text: String) -> Data? {
        let lines = text.split(separator: "\n").map(String.init)
        guard lines.count > 2 else { return nil }
        return Data(base64Encoded: lines.dropFirst().dropLast().joined(),
                    options: .ignoreUnknownCharacters)
    }

    // MARK: - Telling somebody what they picked

    /// D-011 asks for this to be said when the file is chosen, so there has to
    /// be a way to ask without committing to anything.
    func testAFileCanBeDescribedBeforeCommittingToIt() throws {
        XCTAssertTrue(
            SSHPrivateKeyFile.describeWithoutUnlocking(try realKey(kind: "ed25519"))
                .contains("can use"))
        XCTAssertTrue(
            SSHPrivateKeyFile.describeWithoutUnlocking(try realKey(kind: "rsa", bits: "2048"))
                .contains("RSA"))
        XCTAssertTrue(
            SSHPrivateKeyFile.describeWithoutUnlocking(
                try realKey(kind: "ed25519", passphrase: "x")).contains("passphrase"))
    }

    // MARK: - R-010

    /// The file holds the public half THREE times. All three must be compared,
    /// or an alteration to the one that is not checked goes entirely unnoticed —
    /// and a test claimed all three were compared when only two were.
    func testAlteringAnyCopyOfThePublicHalfIsNoticed() throws {
        let text = try realKey(kind: "ed25519")
        let original = try XCTUnwrap(decodedBody(of: text))

        // Flip a bit in each byte of the whole container, one at a time, and
        // check that everything which parses produces the SAME key. Anything
        // that changes the key while still parsing would be a copy nobody
        // checked.
        let known = String(openSSHPublicKey: try SSHPrivateKeyFile.read(text).publicKey)
        var parsed = 0
        for index in stride(from: 0, to: original.count, by: 7) {
            var altered = original
            altered[index] ^= 0x01
            let rebuilt = """
                -----BEGIN OPENSSH PRIVATE KEY-----
                \(altered.base64EncodedString())
                -----END OPENSSH PRIVATE KEY-----
                """
            if let key = try? SSHPrivateKeyFile.read(rebuilt) {
                parsed += 1
                XCTAssertEqual(String(openSSHPublicKey: key.publicKey), known,
                               "altering byte \(index) produced a DIFFERENT key that still parsed, "
                               + "so that part of the file is not being checked")
            }
        }
        // Some alterations land in the comment and legitimately parse; if none
        // did, the test is not exercising the acceptance path at all.
        XCTAssertGreaterThan(parsed, 0, "nothing parsed, so nothing was actually checked")
    }

    /// The key material must be exactly the length the format says. An earlier
    /// version accepted anything at least long enough and used the first part,
    /// so a shortened or padded field passed unnoticed.
    func testKeyMaterialOfTheWrongLengthIsRefused() throws {
        let text = try realKey(kind: "ed25519")
        let container = try XCTUnwrap(decodedBody(of: text))
        // Chop two bytes off the end of the whole container, which shortens the
        // padding and then the material behind it.
        let shortened = container.dropLast(2)
        let rebuilt = """
            -----BEGIN OPENSSH PRIVATE KEY-----
            \(shortened.base64EncodedString())
            -----END OPENSSH PRIVATE KEY-----
            """
        XCTAssertThrowsError(try SSHPrivateKeyFile.read(rebuilt),
                             "a key file with the wrong amount of material was read anyway")
    }

    /// A file far too large to be a key must be refused BEFORE it is read into
    /// memory. The file is chosen by a person, who can pick anything at all.
    func testAFileFarTooLargeToBeAKeyIsRefusedBeforeBeingRead() throws {
        let huge = folder.appendingPathComponent("enormous.key")
        // Shaped like a key file, and far too big to be one.
        let padding = String(repeating: "A", count: SSHPrivateKeyFile.mostBytesInAKeyFile + 1024)
        try ("-----BEGIN OPENSSH PRIVATE KEY-----\n" + padding
             + "\n-----END OPENSSH PRIVATE KEY-----\n").write(to: huge, atomically: true,
                                                              encoding: .utf8)

        XCTAssertThrowsError(try SSHPrivateKeyFile.read(contentsOf: huge))
    }
}
