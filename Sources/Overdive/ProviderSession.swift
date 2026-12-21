import Foundation

extension URLSession {
    static let providerAPI = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
