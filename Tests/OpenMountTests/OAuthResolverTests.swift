import Testing
import Foundation

/// Resolver success paths and the provider-kind branches of resolve(),
/// driven through the stubbed session seam (the real session stays
/// private and token-private).
@Suite
struct OAuthResolverTests {

    @MainActor
    @Test func resolveReturnsNilForCredentialProviders() async {
        // s3/sftp never carry an OAuth identity; no rclone interaction
        // happens because remoteName is nil.
        let rclone = RcloneService(configURL: Fixtures().root.appendingPathComponent("rclone.conf"))
        #expect(await AccountIdentityResolver.resolve(provider: .s3, remoteName: nil, tokenJSON: nil, rclone: rclone) == nil)
        #expect(await AccountIdentityResolver.resolve(provider: .sftp, remoteName: nil, tokenJSON: #"{"access_token":"x"}"#, rclone: rclone) == nil)
    }

    @Test func oneDriveDefaultDriveParsesASuccessfulResponse() async {
        let prefix = "https://graph.microsoft.com/"
        URLProtocolStub.setResponse((200, #"{"id":"b!abc","driveType":"personal","name":"OneDrive"}"#), for: prefix)
        defer { URLProtocolStub.removeResponse(for: prefix) }

        let drive = await AccountIdentityResolver.oneDriveDefaultDrive(
            accessToken: "t", session: StubbedSession.make())
        #expect(drive == OneDriveDrive(id: "b!abc", driveType: "personal"))
    }

    @Test func googleEmailParsesASuccessfulResponse() async {
        let prefix = "https://www.googleapis.com/"
        URLProtocolStub.setResponse((200, #"{"user":{"emailAddress":"who@example.com"}}"#), for: prefix)
        defer { URLProtocolStub.removeResponse(for: prefix) }

        let email = await AccountIdentityResolver.googleEmail(
            accessToken: "t", session: StubbedSession.make())
        #expect(email == "who@example.com")
    }

    @Test func dropboxEmailParsesASuccessfulResponse() async {
        let prefix = "https://api.dropboxapi.com/"
        URLProtocolStub.setResponse((200, #"{"email":"who@dropbox.example"}"#), for: prefix)
        defer { URLProtocolStub.removeResponse(for: prefix) }

        let email = await AccountIdentityResolver.dropboxEmail(
            accessToken: "t", session: StubbedSession.make())
        #expect(email == "who@dropbox.example")
    }
}
