import AVFoundation
import SwiftData
import XCTest
@testable import Fikel

private final class OfflineProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
}

private final class AudioProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        do {
            let data = url.lastPathComponent == "invalid" ? Data("Not audio".utf8) : try Self.audio()
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private static func audio() throws -> Data {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1
            ])
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44100)!
            buffer.frameLength = buffer.frameCapacity
            buffer.floatChannelData![0].update(repeating: 0, count: Int(buffer.frameLength))
            try file.write(from: buffer)
        }
        return try Data(contentsOf: url)
    }
}

final class DownloadManagerTests: XCTestCase {
    @MainActor
    func testUnlikeSurvivesStaleLibraryAndRestart() throws {
        let container = try ModelContainer(for: DownloadedTrack.self, PendingEvent.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let api = APIClient()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let downloads = DownloadManager(api: api, context: container.mainContext, directory: directory)
        let track = Track(id: "testUnlike1", title: "Song", artist: "Artist", liked: true)
        let event = EventPayload(trackId: track.id, type: "unlike", timestamp: .now, track: track.meta)
        container.mainContext.insert(PendingEvent(event))
        try container.mainContext.save()
        let telemetry = TelemetryService(api: api, context: container.mainContext)
        let player = PlayerService(api: api, telemetry: telemetry, downloads: downloads)
        player.updateLibrary([track])
        XCTAssertFalse(player.isLiked(track))
        player.updateLibrary([])
        XCTAssertFalse(player.isLiked(track))
    }

    @MainActor
    func testOfflineRelaunchPreservesFailedDownloadForRetry() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = try ModelContainer(for: DownloadedTrack.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let track = Track(id: "song", title: "Song", artist: "Artist")
        try JSONEncoder().encode([track]).write(to: directory.appending(path: "queue.json"))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineProtocol.self]
        let api = APIClient()
        let offline = DownloadManager(api: api, context: container.mainContext, directory: directory, session: URLSession(configuration: config))
        for _ in 0..<100 where !offline.queue.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(offline.failures.map(\.track), [track])
        config.protocolClasses = [AudioProtocol.self]
        let online = DownloadManager(api: api, context: container.mainContext, directory: directory, session: URLSession(configuration: config))
        XCTAssertEqual(online.failures.map(\.track), [track])
        online.download(online.failures.map(\.track))
        for _ in 0..<100 where !online.queue.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(online.isDownloaded(track))
        XCTAssertTrue(online.failures.isEmpty)
    }

    @MainActor
    func testQueueRecoveryValidationAndOfflinePlayback() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = try ModelContainer(for: DownloadedTrack.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AudioProtocol.self]
        let session = URLSession(configuration: config)
        let api = APIClient()
        let first = Track(id: "first", title: "First", artist: "Artist")
        let second = Track(id: "second", title: "Second", artist: "Artist")
        let invalid = Track(id: "invalid", title: "Invalid", artist: "Artist")
        let pending = try JSONEncoder().encode([first, invalid, first, second])
        try pending.write(to: directory.appending(path: "queue.json"))
        let manager = DownloadManager(api: api, context: container.mainContext, directory: directory, session: session)
        XCTAssertEqual(manager.queue, [first, invalid, second])
        manager.cancel(first)
        manager.download([first, second])
        XCTAssertEqual(manager.queue, [invalid, second, first])
        for _ in 0..<200 where !manager.queue.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(manager.queue.isEmpty)
        XCTAssertEqual(manager.failures.map(\.track), [invalid])
        XCTAssertEqual(manager.downloadedIds, [first.id, second.id])
        XCTAssertGreaterThan(manager.bytesUsed, 0)
        session.invalidateAndCancel()
        let reopened = DownloadManager(api: api, context: container.mainContext, directory: directory, session: session)
        XCTAssertEqual(reopened.tracks.map(\.id), [first.id, second.id])
        XCTAssertEqual(reopened.failures.map(\.track), [invalid])
        XCTAssertTrue(reopened.queue.isEmpty)
        let url = try XCTUnwrap(reopened.localURL(for: first.id))
        XCTAssertTrue(url.isFileURL)
        let decoded = try AVAudioFile(forReading: url)
        XCTAssertGreaterThan(decoded.length, 0)
        reopened.remove(first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(reopened.downloadedIds, [second.id])
        reopened.removeAll()
        XCTAssertEqual(reopened.bytesUsed, 0)
        XCTAssertTrue(reopened.tracks.isEmpty)
        let cleared = DownloadManager(api: api, context: container.mainContext, directory: directory, session: session)
        XCTAssertTrue(cleared.failures.isEmpty)
        XCTAssertTrue(cleared.queue.isEmpty)
    }
}
