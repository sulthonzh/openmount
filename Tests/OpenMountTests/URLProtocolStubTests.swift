import Testing
import Foundation

/// The URLProtocol stub mechanism: a stubbed session serves canned
/// responses by URL prefix and records every request. This is the
/// transport seam for RC-client and dependency-downloader tests.
@Suite
struct URLProtocolStubTests {

    @Test func servesCannedResponseAndRecordsRequest() async throws {
        let prefix = "http://stub-test-\(UUID().uuidString).example/"
        URLProtocolStub.responses[prefix + "vfs/stats"] = (200, #"{"diskCache":{"bytesUsed":42}}"#)

        let session = StubbedSession.make()
        let (data, response) = try await session.data(
            from: URL(string: prefix + "vfs/stats")!)

        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(data: data, encoding: .utf8) == #"{"diskCache":{"bytesUsed":42}}"#)
        #expect(URLProtocolStub.requestedURLs.contains(prefix + "vfs/stats"))

        URLProtocolStub.responses.removeAll()
        URLProtocolStub.requestedURLs.removeAll()
    }

    @Test func failsRequestsMatchingNoResponse() async {
        let prefix = "http://stub-unmatched-\(UUID().uuidString).example/"
        let session = StubbedSession.make()

        do {
            _ = try await session.data(from: URL(string: prefix + "nope")!)
            Issue.record("expected a transport error for an unstubbed URL")
        } catch {
            // Expected: URLError via didFailWithError.
            #expect((error as? URLError) != nil)
        }
        URLProtocolStub.requestedURLs.removeAll()
    }
}
