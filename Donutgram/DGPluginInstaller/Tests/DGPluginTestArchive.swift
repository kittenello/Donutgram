import Foundation
#if canImport(CryptoKit)
import CryptoKit
import DGPluginInstaller
import DGPluginModel
#endif

func dgPluginTestArchive(_ files: [(String, Data)]) -> Data {
    var local = Data()
    var central = Data()
    func word(_ value: UInt32, width: Int = 4) -> Data { return Data((0 ..< width).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }) }
    func crc(_ data: Data) -> UInt32 {
        var result: UInt32 = 0xffffffff
        for byte in data {
            result ^= UInt32(byte)
            for _ in 0 ..< 8 { result = (result >> 1) ^ ((result & 1) == 1 ? 0xedb88320 : 0) }
        }
        return result ^ 0xffffffff
    }
    for (name, data) in files {
        let path = Data(name.utf8)
        let offset = UInt32(local.count)
        let checksum = crc(data)
        local.append(word(0x04034b50))
        local.append(word(20, width: 2)); local.append(word(0x800, width: 2)); local.append(word(0, width: 2))
        local.append(word(0)); local.append(word(checksum)); local.append(word(UInt32(data.count))); local.append(word(UInt32(data.count)))
        local.append(word(UInt32(path.count), width: 2)); local.append(word(0, width: 2)); local.append(path); local.append(data)
        central.append(word(0x02014b50)); central.append(word(20, width: 2)); central.append(word(20, width: 2))
        central.append(word(0x800, width: 2)); central.append(word(0, width: 2)); central.append(word(0))
        central.append(word(checksum)); central.append(word(UInt32(data.count))); central.append(word(UInt32(data.count)))
        central.append(word(UInt32(path.count), width: 2)); central.append(word(0, width: 2)); central.append(word(0, width: 2))
        central.append(word(0, width: 2)); central.append(word(0, width: 2)); central.append(word(0)); central.append(word(offset)); central.append(path)
    }
    let start = UInt32(local.count)
    local.append(central); local.append(word(0x06054b50)); local.append(word(0)); local.append(word(UInt32(files.count), width: 2)); local.append(word(UInt32(files.count), width: 2))
    local.append(word(UInt32(central.count))); local.append(word(start)); local.append(word(0, width: 2))
    return local
}

#if canImport(CryptoKit)
func dgSignedPluginTestArchive(manifestData: Data, sourceData: Data, signingKey: Curve25519.Signing.PrivateKey) throws -> Data {
    let canonicalManifest = try DGPluginCanonicalJSON.encode(JSONDecoder().decode(DGPluginJSON.self, from: manifestData))
    var payload = Data("donutgram.plugin.signature.v1\n".utf8)
    for (name, data) in [("main.js", sourceData), ("manifest.json", canonicalManifest)] {
        payload.append(Data("\(name.utf8.count):\(name):\(DGPluginInstaller.digest(data))\n".utf8))
    }
    let envelope = [
        "algorithm": "Ed25519", "canonicalization": DGPluginCanonicalJSON.format,
        "publicKey": signingKey.publicKey.rawRepresentation.base64EncodedString(),
        "signature": try signingKey.signature(for: payload).base64EncodedString()
    ]
    return dgPluginTestArchive([
        ("main.js", sourceData), ("manifest.json", manifestData), ("signature.json", try JSONEncoder().encode(envelope))
    ])
}
#endif
