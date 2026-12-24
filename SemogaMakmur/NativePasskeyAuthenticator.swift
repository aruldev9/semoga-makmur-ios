import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// Authenticator passkey/WebAuthn native (v1.1.27).
///
/// Webapp sudah punya toggle "Login Biometrik" (Profil & Pengaturan >
/// Keamanan Biometrik) yang memakai passkey/WebAuthn, tetapi
/// WKWebView tidak menyediakan PublicKeyCredential yang bisa dipakai
/// di konteks ini sehingga aktivasi gagal ("The request is not
/// allowed by the user agent or the platform...") dan toggle macet
/// di "Memproses aktivasi biometrik...".
///
/// Kelas ini adalah authenticator platform sungguhan di sisi native:
/// pasangan kunci ES256 (P-256) dibuat di Secure Enclave bila
/// tersedia (cadangan: Keychain), kunci privat dilindungi
/// SecAccessControl biometryCurrentSet sehingga hanya bisa dipakai
/// sesudah Face ID/Touch ID berhasil dan tidak valid lagi bila
/// biometrik terdaftar diganti. Attestation format "none" dan
/// assertion ditandatangani kunci privat itu, jadi server webapp
/// memverifikasi seperti passkey platform biasa. Kunci privat tidak
/// pernah meninggalkan perangkat/Keychain; metadata non-rahasia
/// (credential id, rpId, user handle, kunci publik, sign count)
/// disimpan sebagai item Keychain terpisah.
final class NativePasskeyAuthenticator {
    struct CredentialMeta: Codable {
        var credentialId: String   // base64url
        var rpId: String
        var userHandle: String?    // base64url
        var publicKeyX: String     // base64url
        var publicKeyY: String     // base64url
        var signCount: UInt32
    }

    enum PasskeyError: Error {
        case notAllowed(String)
        case invalidState(String)
        case notSupported(String)
        case unknown(String)

        var domName: String {
            switch self {
            case .notAllowed: return "NotAllowedError"
            case .invalidState: return "InvalidStateError"
            case .notSupported: return "NotSupportedError"
            case .unknown: return "UnknownError"
            }
        }
        var message: String {
            switch self {
            case .notAllowed(let m), .invalidState(let m),
                 .notSupported(let m), .unknown(let m):
                return m
            }
        }
    }

    private static let service = "id.semogamakmur.app.passkey"
    private static let metadataAccount = "credentials"

    static var biometryLabel: String? {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            return nil
        }
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return nil
        }
    }

    // MARK: - Create (registrasi passkey)

    /// options: hasil serialisasi JS dari PublicKeyCredentialCreationOptions.
    /// Mengembalikan kamus untuk diteruskan ke JS (semua biner base64url).
    func create(options: [String: Any], origin: String,
                completion: @escaping (Result<[String: Any], PasskeyError>) -> Void) {
        guard let label = Self.biometryLabel else {
            completion(.failure(.notAllowed(
                "Face ID/Touch ID tidak tersedia atau belum terdaftar di perangkat ini.")))
            return
        }
        let rp = options["rp"] as? [String: Any] ?? [:]
        let rpId = (rp["id"] as? String) ?? Self.host(of: origin) ?? ""
        guard !rpId.isEmpty,
              let challenge = options["challenge"] as? String,
              let clientDataJSON = options["clientDataJSON"] as? String else {
            completion(.failure(.unknown("Opsi passkey dari webapp tidak lengkap.")))
            return
        }
        _ = challenge
        let algorithms = (options["algorithms"] as? [NSNumber])?
            .map { $0.intValue } ?? []
        if !algorithms.isEmpty && !algorithms.contains(-7) {
            completion(.failure(.notSupported(
                "Webapp tidak meminta algoritma ES256 (-7) yang didukung authenticator ini.")))
            return
        }
        let excludeIds = Set((options["excludeCredentialIds"] as? [String]) ?? [])
        var metas = loadMetadata()
        if metas.contains(where: {
            $0.rpId == rpId && excludeIds.contains($0.credentialId)
        }) {
            completion(.failure(.invalidState(
                "Passkey untuk akun ini sudah terdaftar di perangkat ini.")))
            return
        }
        let user = options["user"] as? [String: Any] ?? [:]
        let userHandle = user["id"] as? String

        // Verifikasi pengguna sungguhan sebelum kunci dibuat, supaya
        // flag UV pada authData jujur.
        let context = LAContext()
        context.localizedFallbackTitle = ""
        context.evaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            localizedReason: "Aktifkan login \(label) untuk WMS") { success, _ in
            guard success else {
                DispatchQueue.main.async {
                    completion(.failure(.notAllowed(
                        "Aktivasi \(label) dibatalkan atau gagal.")))
                }
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let credentialId = Self.randomBytes(count: 32)
                    let credentialIdB64 = Self.base64URL(credentialId)
                    let (publicKey, x, y) = try Self.makeKeyPair(
                        credentialId: credentialIdB64)
                    let authData = Self.attestationAuthData(
                        rpId: rpId, credentialId: credentialId, x: x, y: y)
                    let attestationObject = Self.cborAttestationObject(
                        authData: authData)
                    let meta = CredentialMeta(
                        credentialId: credentialIdB64, rpId: rpId,
                        userHandle: userHandle,
                        publicKeyX: Self.base64URL(x),
                        publicKeyY: Self.base64URL(y), signCount: 0)
                    // Ganti kredensial lama untuk rp+user yang sama.
                    metas.removeAll {
                        $0.rpId == rpId && $0.userHandle == userHandle
                    }
                    metas.append(meta)
                    self.saveMetadata(metas)
                    let result: [String: Any] = [
                        "credentialId": credentialIdB64,
                        "clientDataJSON": Self.base64URL(
                            Data(clientDataJSON.utf8)),
                        "attestationObject": Self.base64URL(attestationObject),
                        "authenticatorData": Self.base64URL(authData),
                        "publicKeySPKI": Self.base64URL(
                            Self.spkiPublicKey(publicKey)),
                        "publicKeyAlgorithm": -7
                    ]
                    DispatchQueue.main.async { completion(.success(result)) }
                } catch let error as PasskeyError {
                    DispatchQueue.main.async { completion(.failure(error)) }
                } catch {
                    DispatchQueue.main.async {
                        completion(.failure(.unknown(
                            "Gagal membuat passkey di perangkat ini.")))
                    }
                }
            }
        }
    }

    // MARK: - Get (login passkey)

    func get(options: [String: Any], origin: String,
             completion: @escaping (Result<[String: Any], PasskeyError>) -> Void) {
        guard Self.biometryLabel != nil else {
            completion(.failure(.notAllowed(
                "Face ID/Touch ID tidak tersedia atau belum terdaftar di perangkat ini.")))
            return
        }
        let rpId = (options["rpId"] as? String)
            ?? Self.host(of: origin) ?? ""
        guard let clientDataJSON = options["clientDataJSON"] as? String else {
            completion(.failure(.unknown("Opsi passkey dari webapp tidak lengkap.")))
            return
        }
        let allowIds = (options["allowCredentialIds"] as? [String]) ?? []
        var metas = loadMetadata()
        let candidates = metas.filter {
            $0.rpId == rpId
                && (allowIds.isEmpty || allowIds.contains($0.credentialId))
        }
        guard let meta = candidates.last else {
            completion(.failure(.notAllowed(
                "Belum ada passkey WMS di perangkat ini. Aktifkan dulu Login Biometrik di Profil & Pengaturan.")))
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                var updated = meta
                updated.signCount &+= 1
                let authData = Self.assertionAuthData(
                    rpId: rpId, signCount: updated.signCount)
                let clientDataHash = Data(
                    SHA256.hash(data: Data(clientDataJSON.utf8)))
                let signed = authData + clientDataHash
                let signature = try Self.sign(
                    signed, credentialId: meta.credentialId)
                if let index = metas.firstIndex(where: {
                    $0.credentialId == meta.credentialId
                }) {
                    metas[index] = updated
                    self.saveMetadata(metas)
                }
                var result: [String: Any] = [
                    "credentialId": meta.credentialId,
                    "clientDataJSON": Self.base64URL(
                        Data(clientDataJSON.utf8)),
                    "authenticatorData": Self.base64URL(authData),
                    "signature": Self.base64URL(signature)
                ]
                if let userHandle = meta.userHandle {
                    result["userHandle"] = userHandle
                }
                DispatchQueue.main.async { completion(.success(result)) }
            } catch let error as PasskeyError {
                DispatchQueue.main.async { completion(.failure(error)) }
            } catch {
                DispatchQueue.main.async {
                    completion(.failure(.notAllowed(
                        "Verifikasi biometrik dibatalkan atau gagal.")))
                }
            }
        }
    }

    // MARK: - Kunci

    private static func keyTag(_ credentialId: String) -> Data {
        Data("id.semogamakmur.app.passkey.\(credentialId)".utf8)
    }

    /// Buat pasangan kunci P-256 permanen yang dilindungi biometrik.
    /// Secure Enclave dicoba dulu; bila tidak tersedia (simulator/
    /// perangkat lama) kunci Keychain biasa dengan access control
    /// yang sama.
    private static func makeKeyPair(
        credentialId: String) throws -> (publicKey: Data, x: Data, y: Data) {
        var accessError: Unmanaged<CFError>?
        guard let accessControl = SecAccessControlCreateWithFlags(
            nil,
            kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
            [.biometryCurrentSet, .privateKeyUsage],
            &accessError) else {
            throw PasskeyError.unknown("Gagal menyiapkan perlindungan biometrik.")
        }
        deleteKey(credentialId: credentialId)

        func attributes(useSecureEnclave: Bool) -> [String: Any] {
            var attrs: [String: Any] = [
                kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                kSecAttrKeySizeInBits as String: 256,
                kSecPrivateKeyAttrs as String: [
                    kSecAttrIsPermanent as String: true,
                    kSecAttrApplicationTag as String: keyTag(credentialId),
                    kSecAttrAccessControl as String: accessControl
                ]
            ]
            if useSecureEnclave {
                attrs[kSecAttrTokenID as String] =
                    kSecAttrTokenIDSecureEnclave
            }
            return attrs
        }

        var keyError: Unmanaged<CFError>?
        var privateKey = SecKeyCreateRandomKey(
            attributes(useSecureEnclave: true) as CFDictionary, &keyError)
        if privateKey == nil {
            keyError = nil
            privateKey = SecKeyCreateRandomKey(
                attributes(useSecureEnclave: false) as CFDictionary, &keyError)
        }
        guard let privateKey = privateKey,
              let publicKey = SecKeyCopyPublicKey(privateKey) else {
            throw PasskeyError.unknown("Gagal membuat kunci passkey.")
        }
        var exportError: Unmanaged<CFError>?
        guard let raw = SecKeyCopyExternalRepresentation(
            publicKey, &exportError) as Data?,
            raw.count == 65, raw.first == 0x04 else {
            throw PasskeyError.unknown("Gagal membaca kunci publik passkey.")
        }
        let x = raw.subdata(in: 1..<33)
        let y = raw.subdata(in: 33..<65)
        return (raw, x, y)
    }

    /// Tanda tangani dengan kunci privat; Keychain memunculkan
    /// prompt Face ID/Touch ID karena access control-nya.
    private static func sign(_ data: Data,
                             credentialId: String) throws -> Data {
        let context = LAContext()
        context.localizedFallbackTitle = ""
        let label = biometryLabel ?? "biometrik"
        context.localizedReason = "Masuk ke WMS dengan \(label)"
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: keyTag(credentialId),
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecReturnRef as String: true,
            kSecUseAuthenticationContext as String: context
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let privateKey = item else {
            throw PasskeyError.notAllowed(
                "Passkey tidak bisa dibuka. Mungkin biometrik perangkat berubah; aktifkan ulang Login Biometrik.")
        }
        var signError: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(
            privateKey as! SecKey,
            .ecdsaSignatureMessageX962SHA256,
            data as CFData,
            &signError) as Data? else {
            throw PasskeyError.notAllowed(
                "Verifikasi biometrik dibatalkan atau gagal.")
        }
        return signature
    }

    private static func deleteKey(credentialId: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: keyTag(credentialId)
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: - Authenticator data & CBOR

    private static func rpIdHash(_ rpId: String) -> Data {
        Data(SHA256.hash(data: Data(rpId.utf8)))
    }

    /// authData attestation: rpIdHash | flags UP|UV|AT (0x45) |
    /// signCount 0 | AAGUID nol | panjang credentialId | credentialId
    /// | COSE_Key ES256.
    private static func attestationAuthData(
        rpId: String, credentialId: Data, x: Data, y: Data) -> Data {
        var data = rpIdHash(rpId)
        data.append(0x45)
        data.append(contentsOf: [0, 0, 0, 0])
        data.append(Data(repeating: 0, count: 16))
        let length = UInt16(credentialId.count)
        data.append(UInt8(length >> 8))
        data.append(UInt8(length & 0xFF))
        data.append(credentialId)
        data.append(cborCOSEKey(x: x, y: y))
        return data
    }

    /// authData assertion: rpIdHash | flags UP|UV (0x05) | signCount.
    private static func assertionAuthData(
        rpId: String, signCount: UInt32) -> Data {
        var data = rpIdHash(rpId)
        data.append(0x05)
        data.append(UInt8((signCount >> 24) & 0xFF))
        data.append(UInt8((signCount >> 16) & 0xFF))
        data.append(UInt8((signCount >> 8) & 0xFF))
        data.append(UInt8(signCount & 0xFF))
        return data
    }

    /// attestationObject CBOR: {"fmt":"none","attStmt":{},"authData":...}
    private static func cborAttestationObject(authData: Data) -> Data {
        var data = Data()
        data.append(0xA3)
        data.append(cborText("fmt"))
        data.append(cborText("none"))
        data.append(cborText("attStmt"))
        data.append(0xA0)
        data.append(cborText("authData"))
        data.append(cborBytes(authData))
        return data
    }

    /// COSE_Key EC2 ES256: {1:2, 3:-7, -1:1, -2:x, -3:y}
    private static func cborCOSEKey(x: Data, y: Data) -> Data {
        var data = Data()
        data.append(0xA5)
        data.append(0x01); data.append(0x02)
        data.append(0x03); data.append(0x26)       // -7
        data.append(0x20); data.append(0x01)       // -1: 1 (P-256)
        data.append(0x21); data.append(cborBytes(x)) // -2: x
        data.append(0x22); data.append(cborBytes(y)) // -3: y
        return data
    }

    private static func cborHead(major: UInt8, value: Int) -> Data {
        var data = Data()
        if value < 24 {
            data.append((major << 5) | UInt8(value))
        } else if value < 256 {
            data.append((major << 5) | 24)
            data.append(UInt8(value))
        } else if value < 65536 {
            data.append((major << 5) | 25)
            data.append(UInt8(value >> 8))
            data.append(UInt8(value & 0xFF))
        } else {
            data.append((major << 5) | 26)
            data.append(UInt8((value >> 24) & 0xFF))
            data.append(UInt8((value >> 16) & 0xFF))
            data.append(UInt8((value >> 8) & 0xFF))
            data.append(UInt8(value & 0xFF))
        }
        return data
    }

    private static func cborText(_ text: String) -> Data {
        let bytes = Data(text.utf8)
        return cborHead(major: 3, value: bytes.count) + bytes
    }

    private static func cborBytes(_ bytes: Data) -> Data {
        cborHead(major: 2, value: bytes.count) + bytes
    }

    /// SubjectPublicKeyInfo DER untuk kunci P-256 tak terkompresi.
    private static func spkiPublicKey(_ raw: Data) -> Data {
        let prefix: [UInt8] = [
            0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE,
            0x3D, 0x02, 0x01, 0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D,
            0x03, 0x01, 0x07, 0x03, 0x42, 0x00
        ]
        return Data(prefix) + raw
    }

    // MARK: - Metadata Keychain (non-rahasia)

    private func loadMetadata() -> [CredentialMeta] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.metadataAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return [] }
        return (try? JSONDecoder().decode([CredentialMeta].self, from: data)) ?? []
    }

    private func saveMetadata(_ metas: [CredentialMeta]) {
        guard let data = try? JSONEncoder().encode(metas) else { return }
        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.metadataAccount
        ]
        SecItemDelete(deleteQuery as CFDictionary)
        let add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.metadataAccount,
            kSecAttrAccessible as String:
                kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data
        ]
        SecItemAdd(add as CFDictionary, nil)
    }

    // MARK: - Util

    private static func host(of origin: String) -> String? {
        URL(string: origin)?.host
    }

    private static func randomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
