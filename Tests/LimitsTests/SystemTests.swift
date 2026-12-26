import AppKit
import Foundation
import Testing
@testable import Limits
@testable import LimitsCore

// These parts talk to macOS itself, so they are tried on a real Mac and with the real system.

@MainActor
@Suite(.serialized)
struct WebPageTests {
    /// The app does this at every launch, before anything else has used WebKit.
    @Test func clearsIsolatedStoreBeforeWebKitIsInUse() async {
        await WebPage.forget(account: UUID())
    }

    @Test func sendsRequestsFromThePageAndForgetsIt() async throws {
        let account = UUID()
        let page = WebPage(account: account)
        try await page.open(URL(web: "https://example.com/"))
        let answer = try await page.send(HTTPRequest("GET", URL(web: "https://example.com/")))
        #expect(answer.status == 200 && String(decoding: answer.body, as: UTF8.self).contains("Example Domain"))
        page.cancel()
        await #expect(throws: (any Error).self) { try await page.send(HTTPRequest("GET", URL(web: "https://example.com/"))) }
    }

    @Test func opensOnlyWebAddresses() {
        #expect(WebPage.mayOpen(URL(web: "https://example.com/")) == .allow && WebPage.mayOpen(URL(web: "about:blank")) == .allow)
        #expect(WebPage.mayOpen(URL(web: "someapp://open")) == .cancel && WebPage.mayOpen(URL(web: "file:///etc/hosts")) == .cancel)
    }
}

@Suite struct KeychainTests {
    @Test func keepsReplacesAndDeletesAKey() async throws {
        let account = UUID()
        #expect(try await Keychain.read(account) == nil)
        try await Keychain.save("sk-test-\"quoted\"-\\1", for: account)
        #expect(try await Keychain.read(account) == "sk-test-\"quoted\"-\\1")
        try await Keychain.save("sk-second", for: account)
        #expect(try await Keychain.read(account) == "sk-second")
        await #expect(throws: FetchError.self) { try await Keychain.save("sk-ab…yz", for: account) }
        #expect(try await Keychain.read(account) == "sk-second")
        await Keychain.delete(account)
        #expect(try await Keychain.read(account) == nil)
    }
}

@Suite struct CommandRunnerTests {
    private func shell(_ script: String, _ conversation: [Command.Step] = []) -> Command {
        Command(name: "sh", tool: "sh", arguments: ["-c", script], conversation: conversation,
                install: URL(web: "https://example.com/"), signIn: "")
    }

    @Test func doesNotWaitForAHelperThatStays() async throws {
        let start = Date()
        #expect(try await CommandRunner.output(of: shell("sleep 30 & echo '{\"a\":1}'")) == "{\"a\":1}\n")
        #expect(Date().timeIntervalSince(start) < 10)
    }

    @Test func holdsAConversation() async throws {
        let steps = [Command.Step(send: "one", answer: "\"id\":1"), Command.Step(send: "two", answer: "\"id\":2")]
        let output = try await CommandRunner.output(of: shell("read a; echo \"{\\\"id\\\":1,\\\"got\\\":\\\"$a\\\"}\"; read b; echo \"{\\\"id\\\":2,\\\"got\\\":\\\"$b\\\"}\"; sleep 30", steps))
        #expect(output.contains("\"got\":\"one\"") && output.contains("\"got\":\"two\""))
    }

    @Test func survivesAProgramThatEndsAtOnce() async {
        let steps = (1...20).map { Command.Step(send: "\($0)", answer: "never") }
        await #expect(throws: FetchError.notSignedIn) { try await CommandRunner.output(of: shell("exit 1", steps)) }
    }

    @Test func aProgramCannotOpenTheBrowser() async throws {
        let output = try await CommandRunner.output(of: shell("command -v open; echo \"$BROWSER\""))
        let lines = output.split(whereSeparator: \.isNewline)
        #expect(lines.count == 2 && lines[0] == lines[1] && lines[0].hasSuffix("/quiet/open"))
    }
}

@Suite struct AppPrivacyTests {
    @Test func selectsOnlyHermesCredentials() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let auth = folder.appendingPathComponent("auth.json")
        let input = #"{"access_token":"unrelated","providers":{"other":{"access_token":"unrelated"},"nous":{"access_token":"test","refresh_token":"ignore"}}}"#
        try input.write(to: auth, atomically: true, encoding: .utf8)
        let result = try #require(ProgramCredentials.read(files: [auth.path]))
        #expect(result.contains("test") && !result.contains("ignore") && !result.contains("unrelated"))
        #expect(try String(contentsOf: auth, encoding: .utf8) == input)
    }

    @MainActor @Test func demoDoesNotLoadRealSettings() {
        let settings = AppSettings(demo: true)
        #expect(settings.menuBarAccount == nil && !settings.opensAtLogin)
    }
}
