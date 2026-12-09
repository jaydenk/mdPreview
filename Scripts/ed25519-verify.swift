// ed25519-verify.swift <public-key> <signature> <file>: whether the EdDSA (Ed25519) signature of the file verifies with
// the public key, both in base64 as Sparkle writes them (SUPublicEDKey, and what `sign_update -p` prints). Prints
// "verifies" and exits 0, or says why not and exits 1; 2 for a usage error. Scripts/release.sh runs it with
// `xcrun swift` to prove the key that signed the update is the one the app carries: sign_update can only check a
// signature against the private key's own public key. Takes no secret.
import CryptoKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 4 else {
    FileHandle.standardError.write(Data("usage: ed25519-verify.swift <public-key> <signature> <file>\n".utf8))
    exit(2)
}
func fail(_ message: String) -> Never {
    print(message)
    exit(1)
}
guard let keyData = Data(base64Encoded: arguments[1]), keyData.count == 32,
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData)
else { fail("not a public key: expected 32 bytes in base64") }
guard let signature = Data(base64Encoded: arguments[2]), signature.count == 64
else { fail("not a signature: expected 64 bytes in base64") }
guard let file = try? Data(contentsOf: URL(fileURLWithPath: arguments[3])) else { fail("can't read \(arguments[3])") }
if key.isValidSignature(signature, for: file) {
    print("verifies")
} else {
    fail("the signature does not verify with this public key")
}
