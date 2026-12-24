import XCTest
import CryptoKit
import UIKit
import CoreVideo
import libavcodec
@testable import FTPlayer

final class FTPlayerHTTPTests: UnitTestCase {
    func testSystemHTTPProxyAddressFollowsSettings() throws {
        let settings: [String: Any] = ["HTTPEnable": 1, "HTTPProxy": "proxy.test", "HTTPPort": 80,
                                       "HTTPSEnable": 1, "HTTPSProxy": "secure.test", "HTTPSPort": 8080,
                                       "ExceptionsList": ["*.internal.test"]]
        func address(_ url: String, _ settings: [String: Any]?) throws -> String? {
            SystemHTTPProxy.address(for: try XCTUnwrap(URL(string: url)), settings: settings)
        }
        XCTAssertEqual(try address("http://media.test/a.mp4", settings), "http://proxy.test:80")
        XCTAssertEqual(try address("https://media.test/a.mp4", settings), "http://secure.test:8080")
        XCTAssertNil(try address("https://cdn.internal.test/a.mp4", settings))
        XCTAssertNil(try address("http://127.0.0.1:8080/a.mp4", settings))
        XCTAssertNil(try address("rtsp://media.test/live", settings))
        XCTAssertNil(try address("https://media.test/a.mp4", [:]))
        XCTAssertNil(try address("https://media.test/a.mp4", nil))
    }
    func testLoadControlHysteresisRateAndSizePriority() {
        let config = FTPlayerLoadControlConfiguration(minimumBufferDuration:20,maximumBufferDuration:50,targetBufferBytes:1000)
        var control = FTPlayerLoadControl(configuration:config)
        XCTAssertFalse(control.shouldLoad(mediaAhead:30,bytesAhead:0,rate:1))
        XCTAssertTrue(control.shouldLoad(mediaAhead:19,bytesAhead:0,rate:1))
        XCTAssertTrue(control.shouldLoad(mediaAhead:45,bytesAhead:0,rate:1))
        XCTAssertFalse(control.shouldLoad(mediaAhead:50,bytesAhead:0,rate:1))
        XCTAssertFalse(control.shouldLoad(mediaAhead:30,bytesAhead:0,rate:1))
        XCTAssertTrue(control.shouldLoad(mediaAhead:30,bytesAhead:0,rate:2))
        XCTAssertEqual(config.minimumDuration(rate:16),50)
        XCTAssertFalse(control.shouldLoad(mediaAhead:0,bytesAhead:1000,rate:16))
        var timeFirst = FTPlayerLoadControl(configuration:.init(minimumBufferDuration:20,maximumBufferDuration:50,targetBufferBytes:1000,prioritizesTimeOverSize:true))
        XCTAssertTrue(timeFirst.shouldLoad(mediaAhead:1,bytesAhead:1000,rate:1))
        XCTAssertFalse(timeFirst.shouldLoad(mediaAhead:50,bytesAhead:1000,rate:1))
    }

    func testLoadControlConfigurationHandlesUnknownAndExtremeDurations() {
        for value in [Double.nan,Double.infinity,-1,0,Double.greatestFiniteMagnitude] {
            let config = FTPlayerLoadControlConfiguration(minimumBufferDuration:value,maximumBufferDuration:value)
            XCTAssertTrue(config.minimumBufferDuration.isFinite)
            XCTAssertGreaterThanOrEqual(config.minimumBufferDuration,0.5)
            XCTAssertGreaterThanOrEqual(config.maximumBufferDuration,config.minimumBufferDuration)
            XCTAssertLessThanOrEqual(config.maximumBufferDuration,Double(Int32.max)/1000)
        }
    }

    func testLoadControlDefaultsUseMediaTimeAndSelectedTracks() {
        let config = FTPlayerLoadControlConfiguration()
        for rate: Float in [0.5,1,2,4,8,16] {
            XCTAssertEqual(config.minimumDuration(rate:rate),50)
            var control = FTPlayerLoadControl(configuration:config,video:true,audio:true)
            XCTAssertTrue(control.shouldLoad(mediaAhead:49,bytesAhead:0,rate:rate))
            XCTAssertFalse(control.shouldLoad(mediaAhead:50,bytesAhead:0,rate:rate))
        }
        XCTAssertEqual(config.targetBytes(video:true,audio:true),144179200)
        XCTAssertEqual(config.targetBytes(video:false,audio:true),13107200)
        XCTAssertEqual(config.targetBytes(video:true,audio:false),131072000)
    }


    func testLoadControlVBRWindowIncludesKeyframeAndBothTracks() {
        let video = CacheTrackTimeline(samples:[
            .init(offset:100,size:100,start:0,end:10,keyframe:true),
            .init(offset:1000,size:1000,start:10,end:20,keyframe:false),
            .init(offset:10000,size:10000,start:20,end:30,keyframe:true),
            .init(offset:20000,size:10000,start:30,end:40,keyframe:false)],requiresKeyframe:true)
        let audio = CacheTrackTimeline(samples:[.init(offset:200,size:100,start:0,end:10,keyframe:true),.init(offset:30000,size:500,start:10,end:40,keyframe:true)],requiresKeyframe:false)
        let index = CacheTimelineIndex(tracks:[video,audio],duration:40)
        let window = index.byteWindow(position:12,duration:15)
        XCTAssertEqual(window?.start,100,"Seek preroll requires the preceding keyframe")
        XCTAssertEqual(window?.end,30499,"Audio can lie after the video byte envelope")
        XCTAssertEqual(index.byteWindow(position:25,duration:5)?.start,10000)
    }

    func testCacheTimelineUsesSampleTimesInsteadOfBytePercentage() {
        let track = CacheTrackTimeline(samples: [
            .init(offset: 0, size: 900, start: 0, end: 1, keyframe: true),
            .init(offset: 900, size: 100, start: 1, end: 10, keyframe: true)
        ], requiresKeyframe: true)
        XCTAssertEqual(track.cachedTimes(in: [.init(start: 0, end: 899)]), [.init(start: 0, end: 1)])
        XCTAssertEqual(track.cachedTimes(in: [.init(start: 900, end: 999)]), [.init(start: 1, end: 10)])
    }

    func testCacheTimelinePreservesGapsAndRequiresCompleteKeyframeChain() {
        var samples: [CacheTimelineSample] = []
        for i in 0..<8 {
            samples.append(CacheTimelineSample(offset: Int64(i * 100), size: 100, start: Double(i), end: Double(i + 1), keyframe: i % 4 == 0))
        }
        let track = CacheTrackTimeline(samples: samples, requiresKeyframe: true)
        XCTAssertEqual(track.cachedTimes(in: [.init(start: 100, end: 399)]), [])
        XCTAssertEqual(track.cachedTimes(in: [.init(start: 0, end: 99), .init(start: 200, end: 599)]), [.init(start: 0, end: 1), .init(start: 4, end: 6)])
        XCTAssertEqual(track.cachedTimes(in: [.init(start: 0, end: 98)]), [])
    }

    func testCacheTimelineIntersectsAudioVideoAndRecognizesCompleteFile() {
        let video = CacheTrackTimeline(samples: [.init(offset: 0, size: 100, start: 0, end: 4, keyframe: true)], requiresKeyframe: true)
        let audio = CacheTrackTimeline(samples: [.init(offset: 100, size: 100, start: 0, end: 2, keyframe: true), .init(offset: 200, size: 100, start: 2, end: 4, keyframe: true)], requiresKeyframe: false)
        let index = CacheTimelineIndex(tracks: [video, audio], duration: 4)
        XCTAssertEqual(index.ranges(in: [.init(start: 0, end: 199)], fileSize: 300), [.init(start: 0, end: 2)])
        XCTAssertEqual(index.ranges(in: [.init(start: 0, end: 299)], fileSize: 300), [.init(start: 0, end: 4)])
    }

    func testCacheTimelinePrerollKeyframeEstablishesReferencesAtZero() {
        let track = CacheTrackTimeline(samples: [
            .init(offset: 0, size: 100, start: 0, end: -0.02, keyframe: true),
            .init(offset: 100, size: 100, start: 0, end: 0.02, keyframe: false),
            .init(offset: 200, size: 100, start: 0.02, end: 0.04, keyframe: false)
        ], requiresKeyframe: true)
        XCTAssertEqual(track.cachedTimes(in: [.init(start: 0, end: 299)]), [.init(start: 0, end: 0.04)])
        XCTAssertEqual(track.cachedTimes(in: [.init(start: 100, end: 299)]), [])
    }

    func testSessionCacheStartupClearsLegacyAndOrphansKeepsCurrentProcess() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default; defer { try? fm.removeItem(at: root) }
        for name in ["videos/old.bin", "index/old.json", "sessions/dead-process/old.bin", "sessions/current/live.bin"] {
            let path = root.appendingPathComponent(name)
            try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1,2,3]).write(to: path)
        }
        let current = try FTPlaybackCacheSession.prepareProcessDirectory(root: root, processID: "current")
        XCTAssertTrue(fm.fileExists(atPath: current.appendingPathComponent("live.bin").path))
        for old in ["videos", "index", "sessions/dead-process"] { XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent(old).path)) }
        let next = try FTPlaybackCacheSession.prepareProcessDirectory(root: root, processID: "next-process")
        XCTAssertTrue(fm.fileExists(atPath: next.path)); XCTAssertFalse(fm.fileExists(atPath: current.path), "Cache survived into another process/session")
    }


    private let cacheMB = 1024 * 1024
    func testCacheReviewTruncatedBackingFileDropsInvalidCachedRanges() throws {
        let url = URL(fileURLWithPath: "/unit-cache-" + UUID().uuidString + ".bin")
        let directory = isolatedCacheDirectory(), store = try CacheStore(videoURL: url, directory: directory)
        seedCache(store, spans: [0..<(4 * cacheMB)])
        store.saveIndex(); store.closeHandles()
        let key = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined().prefix(32)
        let file = directory.appendingPathComponent("videos/cache_\(key).bin")
        let handle = try FileHandle(forWritingTo: file); try handle.truncate(atOffset: UInt64(cacheMB)); try handle.close()
        let reopened = try CacheStore(videoURL: url, directory: directory); defer { reopened.closeHandles() }
        XCTAssertEqual(reopened.firstUncachedByte(from: 0), Int64(cacheMB), "Index still claims truncated bytes exist")
        XCTAssertEqual(reopened.cachedByteCount(from: Int64(cacheMB), maximum: 1024), 0)
    }

    func testCacheReviewSeekEndAndEOFNeverRequestsPastFile() throws {
        let url = URL(fileURLWithPath: "/unit-cache-" + UUID().uuidString + ".bin")
        let directory = isolatedCacheDirectory(), store = try CacheStore(videoURL: url, directory: directory)
        seedCache(store, spans: [0..<(24 * cacheMB)])
        let transport = NoRequestCacheTransport()
        let worker = CacheWorker(videoURL: url, cacheStore: store, loader: transport); defer { worker.close() }
        XCTAssertEqual(worker.seekPacket(offset: -17, whence: 2), Int64(24 * cacheMB - 17))
        var bytes = [UInt8](repeating: 0, count: 1024)
        let read = bytes.withUnsafeMutableBufferPointer { worker.readPacket(into: $0.baseAddress!, size: Int32($0.count)) }
        XCTAssertEqual(read, 17)
        XCTAssertEqual(Data(bytes.prefix(17)), cachePattern(24 * cacheMB - 17, 17))
        XCTAssertNil(worker.read(offset: Int64(24 * cacheMB), length: 1024))
        XCTAssertEqual(worker.seekPacket(offset: 0, whence: 2), Int64(24 * cacheMB))
        XCTAssertEqual(worker.seekPacket(offset: Int64(24 * cacheMB + 100), whence: 0), Int64(24 * cacheMB + 100))
        pump(0.2); XCTAssertTrue(transport.requests.isEmpty)
    }

    func testCacheReviewWarmOfflineReopenAndCancelReadRecovery() throws {
        let url = URL(fileURLWithPath: "/unit-cache-" + UUID().uuidString + ".bin")
        let directory = isolatedCacheDirectory(), store = try CacheStore(videoURL: url, directory: directory)
        seedCache(store, spans: [0..<(24 * cacheMB)])
        store.saveIndex(); store.closeHandles()
        let reopened = try CacheStore(videoURL: url, directory: directory)
        let transport = NoRequestCacheTransport()
        let worker = CacheWorker(videoURL: url, cacheStore: reopened, readTimeout: 0.2, loader: transport); defer { worker.close() }
        for offset in [0, 12 * cacheMB, 24 * cacheMB - 1024, 0] {
            worker.cancelRead()
            XCTAssertNil(worker.read(offset: Int64(offset), length: 1024))
            worker.seek(to: Int64(offset))
            XCTAssertEqual(worker.read(offset: Int64(offset), length: 1024), cachePattern(offset, 1024))
        }
        XCTAssertEqual(worker.diagnosticSnapshot["rangeRequests"], 0)
        XCTAssertEqual(worker.diagnosticSnapshot["networkBytes"], 0)
    }

    func testCacheReviewResumeCancelledReadForBufferedSeek() throws {
        let url = URL(fileURLWithPath: "/unit-cache-" + UUID().uuidString + ".bin")
        let directory = isolatedCacheDirectory(), store = try CacheStore(videoURL: url, directory: directory)
        seedCache(store, spans: [0..<(24 * cacheMB)])
        let transport = NoRequestCacheTransport()
        let worker = CacheWorker(videoURL: url, cacheStore: store, loader: transport); defer { worker.close() }
        worker.seek(to: Int64(cacheMB)); worker.cancelRead()
        XCTAssertNil(worker.read(offset: Int64(cacheMB), length: 1024))
        worker.resumeRead() // AVIO soft seek does not call the byte-seek callback.
        XCTAssertEqual(worker.currentOffset, Int64(cacheMB))
        XCTAssertEqual(worker.read(offset: Int64(cacheMB), length: 1024), cachePattern(cacheMB, 1024))
        XCTAssertTrue(transport.requests.isEmpty)
    }

    // Disk full: a failed cache write must not crash; the written bytes stay readable.
    func testCacheDiskWriteFailureKeepsBytesReadableWithoutCrash() throws {
        let url = URL(fileURLWithPath: "/unit-cache-" + UUID().uuidString + ".bin")
        let store = try CacheStore(videoURL: url, directory: isolatedCacheDirectory()); defer { store.closeHandles() }
        store.setTotalFileSize(Int64(4 * cacheMB))
        withFileSizeLimit(UInt64(cacheMB)) {
            store.write(cachePattern(0, 2 * cacheMB), at: 0)
            store.flush()
        }
        XCTAssertEqual(store.cachedByteCount(from: 0, maximum: 2 * cacheMB), 2 * cacheMB)
        XCTAssertEqual(store.read(at: 0, length: 2 * cacheMB), cachePattern(0, 2 * cacheMB))
    }

    // Disk full during playback: reads continue past the memory window and a seek
    // back to evicted bytes downloads them again instead of failing.
    func testCacheDiskWriteFailurePlaybackContinuesWithoutCache() throws {
        let url = URL(fileURLWithPath: "/unit-cache-" + UUID().uuidString + ".bin")
        let size = 24 * cacheMB
        let store = try CacheStore(videoURL: url, directory: isolatedCacheDirectory())
        store.setTotalFileSize(Int64(size))
        let transport = PatternCacheTransport(size: Int64(size)) { [weak self] in self?.cachePattern($0, $1) ?? Data() }
        try withFileSizeLimit(UInt64(cacheMB)) {
            let worker = CacheWorker(videoURL: url, cacheStore: store, loader: transport); defer { worker.close() }
            let chunk = 256 * 1024
            var bytes = [UInt8](repeating: 0, count: chunk)
            func readNext() -> Data {
                let offset = Int(worker.currentOffset)
                let count = bytes.withUnsafeMutableBufferPointer { worker.readPacket(into: $0.baseAddress!, size: Int32(chunk)) }
                XCTAssertGreaterThan(count, 0, "read failed at offset \(offset)")
                let data = Data(bytes.prefix(max(0, Int(count))))
                XCTAssertEqual(data, cachePattern(offset, data.count), "wrong bytes at offset \(offset)")
                return data
            }
            var offset = 0
            while offset < size {
                let data = readNext()
                guard !data.isEmpty else { XCTFail("read stalled at offset \(offset)"); break }
                offset += data.count
            }
            XCTAssertEqual(offset, size)
            let requestsBeforeSeek = transport.requests.count
            XCTAssertEqual(worker.seekPacket(offset: 0, whence: 0), 0)
            try require(!readNext().isEmpty, "seek back after disk failure returned no data")
            XCTAssertGreaterThan(transport.requests.count, requestsBeforeSeek, "evicted bytes must be downloaded again")
        }
    }

    /// An HTTP 200 server streams to EOF. In RAM-only mode the worker must pause the
    /// transfer instead of evicting bytes the reader has not consumed yet.
    func testCacheMemoryFallbackPausesFullBodyTransferAheadOfReader() throws {
        let url = URL(fileURLWithPath: "/unit-cache-" + UUID().uuidString + ".bin")
        let size = 24 * cacheMB, chunk = 256 * 1024
        let store = try CacheStore(videoURL: url, directory: isolatedCacheDirectory())
        store.setTotalFileSize(Int64(size))
        let transport = PatternCacheTransport(size: Int64(size), supportsRange: false) { [weak self] in self?.cachePattern($0, $1) ?? Data() }
        try withFileSizeLimit(0) {
            let worker = CacheWorker(videoURL: url, cacheStore: store, loader: transport); defer { worker.close() }
            var bytes = [UInt8](repeating: 0, count: chunk)
            var consumed = 0
            while consumed < chunk {
                let count = bytes.withUnsafeMutableBufferPointer { worker.readPacket(into: $0.baseAddress!, size: Int32(chunk - consumed)) }
                try require(count > 0, "read failed at offset \(consumed): \(count)")
                consumed += Int(count)
            }
            XCTAssertTrue(store.isMemoryOnly)
            let deadline = Date().addingTimeInterval(10)
            while transport.isTransferring, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
            // Without the pause, each full-body transfer evicts unread bytes and refill restarts it forever.
            XCTAssertFalse(transport.isTransferring, "transfer neither paused nor finished; requests=\(transport.requests.count)")
            XCTAssertLessThanOrEqual(transport.requests.count, 2, "idle reader must not trigger re-downloads")
            let next = Int64(chunk)
            XCTAssertTrue(store.cachedRanges().contains { $0.start <= next && next <= $0.end }, "unread bytes were evicted: \(store.cachedRanges())")
            XCTAssertEqual(store.read(at: next, length: chunk), cachePattern(chunk, chunk))
        }
    }

    /// Simulates a full disk at the OS level: writes past `bytes` fail with EFBIG.
    private func withFileSizeLimit<T>(_ bytes: UInt64, _ body: () throws -> T) rethrows -> T {
        var original = rlimit()
        getrlimit(RLIMIT_FSIZE, &original)
        let originalSignal = signal(SIGXFSZ, SIG_IGN)
        var limited = original
        limited.rlim_cur = rlim_t(bytes)
        setrlimit(RLIMIT_FSIZE, &limited)
        defer { setrlimit(RLIMIT_FSIZE, &original); signal(SIGXFSZ, originalSignal) }
        return try body()
    }

    func testCacheStoreReadFailureDoesNotCrash() throws {
        let url = URL(fileURLWithPath: "/unit-cache-" + UUID().uuidString + ".bin")
        let store = try CacheStore(videoURL: url, directory: isolatedCacheDirectory()); defer { store.closeHandles() }
        let key = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined().prefix(32)
        let data = cachePattern(0, 4096)
        store.write(data, at: 0)
        store.flush()
        // A write-only descriptor makes read(2) fail with an I/O error.
        let restore = try breakDescriptor(endingWith: "/cache_\(key).bin", mode: O_RDONLY, replacementMode: O_WRONLY)
        XCTAssertNil(store.read(at: 0, length: data.count))
        restore()
        XCTAssertEqual(store.read(at: 0, length: data.count), data, "Store did not recover after a failed read")
    }

    /// Replaces the descriptor opened on `suffix` with `mode` by one opened with `replacementMode`.
    /// Returns a closure that puts the original descriptor back.
    private func breakDescriptor(endingWith suffix: String, mode: Int32, replacementMode: Int32) throws -> () -> Void {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let fd = try XCTUnwrap((Int32(0)..<Int32(getdtablesize())).first { fd in
            fcntl(fd, F_GETPATH, &path) != -1 && String(cString: path).hasSuffix(suffix) && fcntl(fd, F_GETFL) & O_ACCMODE == mode
        }, "Cache descriptor not found")
        XCTAssertNotEqual(fcntl(fd, F_GETPATH, &path), -1)
        let saved = dup(fd), replacement = open(path, replacementMode)
        XCTAssertGreaterThanOrEqual(saved, 0); XCTAssertGreaterThanOrEqual(replacement, 0)
        XCTAssertEqual(dup2(replacement, fd), fd); close(replacement)
        return { XCTAssertEqual(dup2(saved, fd), fd); close(saved) }
    }

    private func isolatedCacheDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func cachePattern(_ offset: Int, _ count: Int) -> Data {
        Data((offset..<(offset + count)).map { UInt8(truncatingIfNeeded: $0 ^ ($0 >> 9) ^ ($0 >> 17)) })
    }

    private func seedCache(_ store: CacheStore, spans: [Range<Int>]) {
        store.setTotalFileSize(Int64(24 * cacheMB))
        for span in spans { store.write(cachePattern(span.lowerBound, span.count), at: Int64(span.lowerBound)) }
        store.flush()
    }

    private func metadataResponse(_ fields: [String: String] = [:]) throws -> HTTPURLResponse {
        try XCTUnwrap(HTTPURLResponse(url: URL(fileURLWithPath: "/unit-http-response"),
                                      statusCode: 206, httpVersion: "HTTP/1.1", headerFields: fields))
    }

    func testHTTPRangeParsesKnownAndUnknownTotals() throws {
        let known = StreamingLoader.responseRange(try metadataResponse([
            "Content-Range": "BYTES\t4096-5119/8192", "Content-Length": "1024"]))
        XCTAssertEqual(known?.start, 4096)
        XCTAssertEqual(known?.end, 5119)
        XCTAssertEqual(known?.total, 8192)
        let unknown = StreamingLoader.responseRange(try metadataResponse(["Content-Range": "bytes 4096-5119/*"]))
        XCTAssertEqual(unknown?.start, 4096)
        XCTAssertEqual(unknown?.end, 5119)
        XCTAssertNil(unknown?.total)
    }

    func testHTTPRangeRejectsMissingMalformedAndUnsupportedUnits() throws {
        XCTAssertNil(StreamingLoader.responseRange(try metadataResponse()))
        for value in ["", "bytes", "bytes 0-1", "items 0-1/2", "bytes 0-1/2/3", "bytes 0-1-2/3", "bytes 0-1/2 extra", "bytes */2"] {
            XCTAssertNil(StreamingLoader.responseRange(try metadataResponse(["Content-Range": value])), value)
        }
    }

    func testHTTPRangeRejectsNegativeReversedAndOverflowingBounds() throws {
        for value in ["bytes -1-2/10", "bytes 4-2/10", "bytes 0-9223372036854775807/*", "bytes 0-9223372036854775808/*", "bytes 9223372036854775808-9223372036854775809/*"] {
            XCTAssertNil(StreamingLoader.responseRange(try metadataResponse(["Content-Range": value])), value)
        }
    }

    func testHTTPRangeRejectsTotalsNotContainingResponse() throws {
        for value in ["bytes 0-9/9", "bytes 0-9/0", "bytes 0-9/-1", "bytes 0-9/nan", "bytes 0-9/9223372036854775808"] {
            XCTAssertNil(StreamingLoader.responseRange(try metadataResponse(["Content-Range": value])), value)
        }
    }

    func testHTTPRangeRejectsContentLengthMismatch() throws {
        for length in ["9", "11", "0"] {
            XCTAssertNil(StreamingLoader.responseRange(try metadataResponse([
                "Content-Range": "bytes 100-109/200", "Content-Length": length])), length)
        }
        let valid = StreamingLoader.responseRange(try metadataResponse([
            "Content-Range": "bytes 100-109/200", "Content-Length": "10"]))
        XCTAssertEqual(valid?.start, 100)
        XCTAssertEqual(valid?.end, 109)
    }

    func testHTTPRangeAcceptsSingleByteAndLastRepresentableBounds() throws {
        let first = StreamingLoader.responseRange(try metadataResponse([
            "Content-Range": "bytes 0-0/1", "Content-Length": "1"]))
        XCTAssertEqual(first?.start, 0)
        XCTAssertEqual(first?.end, 0)
        XCTAssertEqual(first?.total, 1)
        let last = StreamingLoader.responseRange(try metadataResponse([
            "Content-Range": "bytes 9223372036854775806-9223372036854775806/9223372036854775807", "Content-Length": "1"]))
        XCTAssertEqual(last?.start, Int64.max - 1)
        XCTAssertEqual(last?.end, Int64.max - 1)
        XCTAssertEqual(last?.total, Int64.max)
    }

    func testHTTPEncodingAcceptsAbsentOrOnlyIdentity() throws {
        XCTAssertFalse(StreamingLoader.hasContentEncoding(try metadataResponse()))
        for value in ["", "identity", "IDENTITY", " identity ", "identity, Identity", ", ,"] {
            XCTAssertFalse(StreamingLoader.hasContentEncoding(try metadataResponse(["Content-Encoding": value])), value)
        }
    }

    func testHTTPEncodingRejectsAnyNonIdentityCoding() throws {
        for value in ["gzip", "GZip", "br", "deflate", "identity, gzip", "gzip, identity", "identity, br, identity"] {
            XCTAssertTrue(StreamingLoader.hasContentEncoding(try metadataResponse(["Content-Encoding": value])), value)
        }
    }

    /// A user-initiated proxy read waits on CacheWorker's condition for these callbacks.
    /// Prefetch starts transfers at utility QoS; the waker must not inherit it.
    func testStreamingLoaderCallbacksRunAtUserInitiatedWhenStartedFromUtility() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("loader-qos-\(UUID().uuidString)")
        try Data(count: 1024).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let loader = StreamingLoader(url: file)
        defer { loader.invalidate() }
        let delivered = expectation(description: "data")
        delivered.assertForOverFulfill = false
        var callbackQoS = QOS_CLASS_UNSPECIFIED
        loader.onData = { _, _ in
            callbackQoS = qos_class_self()
            delivered.fulfill()
        }
        DispatchQueue(label: "unit.loader.utility", qos: .utility).async { loader.start(from: 0) }
        wait(for: [delivered], timeout: 5)
        XCTAssertGreaterThanOrEqual(callbackQoS.rawValue, QOS_CLASS_USER_INITIATED.rawValue,
                                    "Waker QoS \(callbackQoS.rawValue) is below the proxy's user-initiated wait")
    }

}

/// Serves deterministic bytes for each requested range on a background queue.
private final class PatternCacheTransport: HTTPStreamingLoading {
    var onData: ((Data, Int64) -> Void)?
    var onFileSize: ((Int64) -> Void)?
    var onComplete: ((Error?) -> Void)?
    var onRangeSupport: ((Bool) -> Void)?
    var onResponse: ((URL?) -> Void)?
    var onActivity: (() -> Void)?
    private let size: Int64
    private let pattern: (Int, Int) -> Data
    private let queue = DispatchQueue(label: "unit.pattern-transport")
    private let lock = NSLock()
    private var token = 0
    private var recorded: [Int64] = []
    var requests: [Int64] { lock.lock(); defer { lock.unlock() }; return recorded }
    private let supportsRange: Bool
    private var running = 0
    /// True while a started transfer still delivers bytes.
    var isTransferring: Bool { lock.withLock { running > 0 } }
    /// `supportsRange: false` behaves like an HTTP 200 server: the body runs to EOF.
    init(size: Int64, supportsRange: Bool = true, pattern: @escaping (Int, Int) -> Data) {
        self.size = size; self.supportsRange = supportsRange; self.pattern = pattern
    }
    func start(from offset: Int64, to end: Int64?) {
        lock.lock(); token += 1; running += 1; let current = token; recorded.append(offset); lock.unlock()
        let last = supportsRange ? min(end ?? size - 1, size - 1) : size - 1, pattern = pattern
        let onData = onData, onComplete = onComplete, onRangeSupport = onRangeSupport, supportsRange = supportsRange
        queue.async { [weak self] in
            defer { self?.lock.withLock { self?.running -= 1 } }
            onRangeSupport?(supportsRange)
            var position = offset
            while position <= last {
                guard let self, self.lock.withLock({ self.token == current }) else { return }
                let count = Int(min(Int64(64 * 1024), last - position + 1))
                onData?(pattern(Int(position), count), position)
                position += Int64(count)
            }
            onComplete?(nil)
        }
    }
    func getFileSize(completion: @escaping (Int64?) -> Void) { completion(size) }
    func cancel() { lock.lock(); token += 1; lock.unlock() }
    func invalidate() { cancel() }
}

/// No socket/session is created. Any attempted transfer is observable by the test.
private final class NoRequestCacheTransport: HTTPStreamingLoading {
    var onData: ((Data, Int64) -> Void)?
    var onFileSize: ((Int64) -> Void)?
    var onComplete: ((Error?) -> Void)?
    var onRangeSupport: ((Bool) -> Void)?
    var onResponse: ((URL?) -> Void)?
    var onActivity: (() -> Void)?
    private let lock = NSLock()
    private var recorded: [String] = []
    var requests: [String] { lock.lock(); defer { lock.unlock() }; return recorded }
    func start(from offset: Int64, to end: Int64?) {
        lock.lock(); recorded.append("range \(offset)-\(end.map(String.init) ?? "")"); lock.unlock()
    }
    func getFileSize(completion: @escaping (Int64?) -> Void) {
        lock.lock(); recorded.append("size"); lock.unlock()
        completion(nil)
    }
    func cancel() {}
    func invalidate() {}
}
