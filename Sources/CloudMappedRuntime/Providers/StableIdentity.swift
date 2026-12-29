// =============================================================================
// CloudMapped — StableIdentity.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   Working out a lasting identity for a file, on the many services that do not
//   give one.
//
// WHY IT IS SHARED RATHER THAN WRITTEN TWICE
//   S3 and SFTP have the same problem for different reasons — object storage has
//   only a key, and SFTP has only a path — and both need the same answer. Two
//   copies of a rule about identity would drift, and the day they disagree is
//   the day the same file gets two identities on one machine.
//
// WHY IT IS DERIVED RATHER THAN RANDOM
//   So that two runs looking at the same unrenamed file agree about what it is,
//   even with nothing written down. A random identity minted on every start
//   would make every restart look as though the whole account had been replaced.
//
// WHAT IT DOES NOT SOLVE
//   A rename. When a file moves, the derived value moves with the name, so the
//   identity has to be carried across deliberately — which is what the durable
//   record is for. This is only the answer for a file nobody has renamed.
// =============================================================================

import Foundation
import CloudMappedCore

public enum StableIdentity {

    /// The identity a location should have the first time it is seen.
    ///
    /// Built from the ACCOUNT as well as the location, because §42 says two
    /// accounts on the same service are different scopes and must never be
    /// merged — the same path in two accounts is two different files.
    ///
    /// The location is taken as bytes rather than as text. A name that is not
    /// readable text still has to produce a stable answer, and two names that
    /// look the same but are different bytes must produce different ones.
    public static func forLocation(_ location: [UInt8], inAccount account: UUID) -> UUID {
        var seed = Array(account.uuidString.utf8)
        seed.append(0)
        seed.append(contentsOf: location)
        let hex = AWSSignatureV4.sha256Hex(Data(seed))

        var bytes: [UInt8] = []
        var index = hex.startIndex
        while bytes.count < 16, index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16) ?? 0)
            index = next
        }
        // Stamped as a version-8 identifier: the version reserved for ones a
        // program works out for itself, which is exactly what this is.
        bytes[6] = (bytes[6] & 0x0F) | 0x80
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5],
                           bytes[6], bytes[7], bytes[8], bytes[9], bytes[10], bytes[11],
                           bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// The same, for a location that is ordinary text.
    public static func forLocation(_ location: String, inAccount account: UUID) -> UUID {
        forLocation(Array(location.utf8), inAccount: account)
    }
}
