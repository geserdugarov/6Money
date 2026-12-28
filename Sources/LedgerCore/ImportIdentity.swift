import Crypto
import Foundation

/// The v1 import identity: stable record IDs and source fingerprints derived from file bytes.
/// The format is fixed. See the architecture plan before changing anything here.
public enum ImportIdentity {
    public static let namespace = UUID(uuidString: "22567d33-1f45-5af1-b0a3-843ee64f7b3a")!

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// NFC-normalizes each field and prefixes its UTF-8 bytes with their decimal count and `#`.
    public static func encode(_ fields: [String]) -> Data {
        var data = Data()
        for field in fields {
            let bytes = Array(field.precomposedStringWithCanonicalMapping.utf8)
            data.append(contentsOf: Array("\(bytes.count)#".utf8))
            data.append(contentsOf: bytes)
        }
        return data
    }

    /// A UUIDv5 for a record created by importing the file with `fileDigest`.
    public static func recordID(tag: String, fileDigest: String, key: [String] = []) -> UUID {
        var input = withUnsafeBytes(of: namespace.uuid) { Data($0) }
        input.append(encode([tag, fileDigest] + key))
        var bytes = Array(Insecure.SHA1.hash(data: input).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    /// SHA-256 over the ten canonical source fields of a transaction record.
    public static func fingerprint(_ canonicalFields: [String]) -> String {
        sha256Hex(encode(canonicalFields))
    }
}

/// Splits a legacy category label of the form `Parent (Child)`.
public enum CategoryLabel {
    /// Splits only when the parentheses balance, the label ends in `)`, the matching `(`
    /// follows a space, and both names are nonempty. Otherwise the whole label is the parent.
    public static func split(_ label: String) -> (parent: String, child: String?) {
        let characters = Array(label)
        var depth = 0
        for character in characters {
            if character == "(" {
                depth += 1
            } else if character == ")" {
                depth -= 1
                if depth < 0 { return (label, nil) }
            }
        }
        guard depth == 0, characters.last == ")" else { return (label, nil) }

        var opening: Int?
        for index in stride(from: characters.count - 1, through: 0, by: -1) {
            if characters[index] == ")" {
                depth += 1
            } else if characters[index] == "(" {
                depth -= 1
                if depth == 0 {
                    opening = index
                    break
                }
            }
        }
        guard let opening, opening >= 1, characters[opening - 1] == " " else { return (label, nil) }
        let parent = String(characters[0..<(opening - 1)])
        let child = String(characters[(opening + 1)..<(characters.count - 1)])
        guard !parent.isEmpty, !child.isEmpty else { return (label, nil) }
        return (parent, child)
    }
}
