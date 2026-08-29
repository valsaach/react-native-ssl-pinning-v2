import Foundation
import Alamofire

/// Alamofire-backed networking used by `RNSslPinning.m`. Replaces the former
/// `AFURLSessionManager`/`AFSecurityPolicy` (AFNetworking) integration —
/// AFNetworking was deprecated and archived by its own maintainers in 2023.
///
/// `completion` always receives the real `HTTPURLResponse` (when the server
/// was reached at all) plus whatever body bytes came back, mirroring the
/// previous AFNetworking completion shape so `RNSslPinning.m`'s response/
/// error marshalling logic (status, headers, bodyString/base64) is unchanged.
@objc(RNSslPinningNetworking)
public final class RNSslPinningNetworking: NSObject {

    public typealias RNNetworkCompletion = (
        _ response: HTTPURLResponse?,
        _ bodyData: Data?,
        _ error: NSError?
    ) -> Void

    @objc(performRequest:pkPinning:disableAllSecurity:completion:)
    public static func performRequest(
        _ request: NSMutableURLRequest,
        pkPinning: Bool,
        disableAllSecurity: Bool,
        completion: @escaping RNNetworkCompletion
    ) {
        let session = makeSession(host: request.url?.host, pkPinning: pkPinning, disableAllSecurity: disableAllSecurity)
        session.request(request as URLRequest)
            .validate(statusCode: 200..<300)
            .responseData { response in
                handle(response: response, completion: completion)
            }
    }

    @objc(performMultipartRequest:pkPinning:disableAllSecurity:parts:completion:)
    public static func performMultipartRequest(
        _ request: NSMutableURLRequest,
        pkPinning: Bool,
        disableAllSecurity: Bool,
        parts: [[Any]],
        completion: @escaping RNNetworkCompletion
    ) {
        guard let url = request.url else {
            completion(nil, nil, NSError(domain: "RNSslPinning", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid URL"]))
            return
        }

        let session = makeSession(host: url.host, pkPinning: pkPinning, disableAllSecurity: disableAllSecurity)
        let method = HTTPMethod(rawValue: request.httpMethod ?? "POST")
        let headers = HTTPHeaders(request.allHTTPHeaderFields ?? [:])

        session.upload(multipartFormData: { formData in
            appendParts(parts, to: formData)
        }, to: url, method: method, headers: headers)
        .validate(statusCode: 200..<300)
        .responseData { response in
            handle(response: response, completion: completion)
        }
    }

    // MARK: - Trust manager / pinning

    /// Mirrors the previous `AFSecurityPolicy` mode selection 1:1:
    /// `disableAllSecurity` -> no trust evaluation for the host,
    /// `pkPinning` -> public-key pinning, default -> whole-certificate pinning.
    /// Certificates are still sourced by scanning every `.cer` file bundled
    /// at the app's resource root, matching `AFSecurityPolicy
    /// certificatesInBundle:`'s (non-recursive) behavior exactly, so the
    /// documented iOS pinning behavior (docs/ARCHITECTURE.md §4.5) is
    /// unchanged by this migration.
    private static func makeSession(host: String?, pkPinning: Bool, disableAllSecurity: Bool) -> Session {
        guard let host = host else {
            // No resolvable host — fall back to standard system trust evaluation
            // rather than silently disabling validation.
            return Session()
        }

        if disableAllSecurity {
            return Session(serverTrustManager: ServerTrustManager(evaluators: [host: DisabledTrustEvaluator()]))
        }

        let certificates = bundledCertificates()
        let evaluator: ServerTrustEvaluating = pkPinning
            ? PublicKeysTrustEvaluator(
                keys: certificates.compactMap { SecCertificateCopyKey($0) },
                performDefaultValidation: true,
                validateHost: true
              )
            : PinnedCertificatesTrustEvaluator(
                certificates: certificates,
                acceptSelfSignedCertificates: true,
                performDefaultValidation: true,
                validateHost: true
              )

        return Session(serverTrustManager: ServerTrustManager(evaluators: [host: evaluator]))
    }

    private static func bundledCertificates() -> [SecCertificate] {
        let paths = Bundle.main.paths(forResourcesOfType: "cer", inDirectory: nil)
        return paths.compactMap { path -> SecCertificate? in
            guard let data = FileManager.default.contents(atPath: path) else { return nil }
            return SecCertificateCreateWithData(nil, data as CFData)
        }
    }

    // MARK: - Multipart body

    /// Mirrors RN's `FormData._parts` shape, same as the former
    /// `isFilePart:`/`appendFormDataFilePart:` Obj-C helpers.
    private static func appendParts(_ parts: [[Any]], to formData: MultipartFormData) {
        for part in parts {
            guard part.count == 2, let key = part[0] as? String else { continue }

            if let fileInfo = part[1] as? [String: Any],
               let type = fileInfo["type"] as? String,
               let pathString = (fileInfo["uri"] as? String) ?? (fileInfo["path"] as? String),
               let fileURL = URL(string: pathString) {
                let fileName = (fileInfo["name"] as? String) ?? (fileInfo["fileName"] as? String) ?? fileURL.lastPathComponent
                formData.append(fileURL, withName: key, fileName: fileName, mimeType: type)
            } else if let value = part[1] as? String, let data = value.data(using: .utf8) {
                formData.append(data, withName: key)
            }
        }
    }

    // MARK: - Response handling

    private static func handle(response: AFDataResponse<Data>, completion: RNNetworkCompletion) {
        switch response.result {
        case .success(let data):
            completion(response.response, data, nil)
        case .failure(let error):
            completion(response.response, response.data, error as NSError)
        }
    }
}
