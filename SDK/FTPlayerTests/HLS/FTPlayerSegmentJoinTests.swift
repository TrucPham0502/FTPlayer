import XCTest
import CoreVideo
import libavcodec
import libavformat
import libavutil
@testable import FTPlayer

/// Independent MP4 segments whose real length exceeds their EXTINF duration.
final class FTPlayerSegmentJoinTests: MediaTestCase {
    private static let declared: [Double] = [2, 3, 2]
    private static let realLength = 4.0, fps = 24.0
    private static var framesPerSegment: Int { Int(realLength * fps) }
    private var server: FixtureHTTPServer?

    override func tearDownWithError() throws {
        try super.tearDownWithError()
        server?.stop()
    }

    /// Serves three 4 s files declared as 2, 3 and 2 s. Without a header duration
    /// the background probe fails and only reading the files reveals their length.
    private func playlist(headerDuration: Bool) throws -> URL {
        let name = headerDuration ? "short-extinf" : "short-extinf-no-header"
        let index = try SyntheticMedia.cached("\(name)/index.m3u8") { index in
            let folder = index.deletingLastPathComponent(), first = folder.appendingPathComponent("0.mp4")
            try SyntheticMedia.write(.init(duration: Self.realLength, muxerOptions: ["movflags": "+faststart"]), to: first)
            var data = try Data(contentsOf: first)
            if !headerDuration {
                let mvhd = try XCTUnwrap(data.range(of: Data("mvhd".utf8)))
                data.replaceSubrange(mvhd.upperBound + 16..<mvhd.upperBound + 20, with: Data(count: 4))
            }
            var text = "#EXTM3U\n#EXT-X-TARGETDURATION:3\n"
            for (i, duration) in Self.declared.enumerated() {
                try data.write(to: folder.appendingPathComponent("\(i).mp4"))
                text += "#EXT-X-DISCONTINUITY\n#EXTINF:\(duration),\n\(i).mp4\n"
            }
            try (text + "#EXT-X-ENDLIST\n").write(to: index, atomically: true, encoding: .utf8)
        }
        server = try FixtureHTTPServer(root: index.deletingLastPathComponent())
        return server!.url("index.m3u8")
    }

    /// Records the source frame number painted by `SyntheticMedia` as background luma.
    private func recordFrames(_ session: PlaybackSession) -> () -> [(index: Int, time: Double)] {
        var frames: [(index: Int, time: Double)] = []
        session.sink.inspectFrame = { buffer, time in
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return }
            let row = base.assumingMemoryBound(to: UInt8.self) + 100 * CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            // The moving bar covers at most one of these two columns.
            frames.append((Int(min(row[4], row[630])) - 40, time))
        }
        return { frames }
    }

    private func checkPacketOrder(headerDuration: Bool) throws {
        let format = FTFormatContext(contentURL: try playlist(headerDuration: headerDuration), videoFormat: .m3u8)
        defer { format.destroy() }
        format.setupSync(useCache: false)
        XCTAssertNil(format.error)
        var packet = av_packet_alloc()
        defer { av_packet_free(&packet) }
        var segments: [String: (first: Double, end: Double, count: Int)] = [:], order: [String] = []
        while format.readFrame(packet) >= 0 {
            let value = packet!.pointee
            defer { av_packet_unref(packet) }
            guard Int(value.stream_index) == format.videoTrack?.index else { continue }
            var size = 0, metadata: OpaquePointer?
            let bytes = av_packet_get_side_data(packet, AV_PKT_DATA_STRINGS_METADATA, &size)
            XCTAssertGreaterThanOrEqual(av_packet_unpack_dictionary(bytes, size, &metadata), 0)
            defer { av_dict_free(&metadata) }
            let key = String(cString: try XCTUnwrap(av_dict_get(metadata, "lavf.concatdec.start_time", nil, 0)).pointee.value)
            let time = Double(value.pts) * format.videoTimebase - format.startTime
            if segments[key] == nil { order.append(key); segments[key] = (time, time, 0) }
            segments[key]!.first = min(segments[key]!.first, time)
            segments[key]!.end = max(segments[key]!.end, time + 1 / Self.fps)
            segments[key]!.count += 1
        }
        XCTAssertEqual(order.count, 3)
        for key in order { XCTAssertEqual(segments[key]?.count, Self.framesPerSegment, "Pictures were lost") }
        for (previous, next) in zip(order, order.dropFirst()) {
            XCTAssertGreaterThanOrEqual(segments[next]!.first, segments[previous]!.end - 0.005,
                "The next file starts before the previous file ends")
            XCTAssertLessThan(segments[next]!.first, segments[previous]!.end + 0.1, "The join left a gap")
        }
        XCTAssertEqual(format.duration, 12, accuracy: 0.2)
    }
    func testLongFilesKeepPacketsInOrder() throws { try checkPacketOrder(headerDuration: true) }
    func testLongFilesWithoutHeaderDurationKeepPacketsInOrder() throws { try checkPacketOrder(headerDuration: false) }

    private func checkPlayback(headerDuration: Bool, cache: Bool) throws {
        let session = PlaybackSession(url: try playlist(headerDuration: headerDuration), cache: cache, policy: .ffmpeg)
        sessions.append(session)
        let frames = recordFrames(session)
        var readyDuration = 0.0
        session.onReady = { readyDuration = session.player.duration }
        session.start()
        try require(until(10) { session.ready || session.failure != nil }, "Not ready")
        XCTAssertNil(session.failure)
        if headerDuration {
            try require(until(3) { abs(session.player.duration - 12) < 0.2 }, "Duration was not updated: \(session.player.duration)")
            XCTAssertLessThan(session.player.currentTime, Self.realLength, "The update must not wait for playback")
        } else {
            XCTAssertLessThan(readyDuration, 12, "No header: opening must not wait for real lengths")
        }
        var previous = session.player.currentTime, backward = 0.0, forward = 0.0
        while session.finished == 0, session.failure == nil, session.player.currentTime < 13 {
            guard until(5, { session.player.currentTime != previous || session.finished > 0 }) else { break }
            let clock = session.player.currentTime
            backward = max(backward, previous - clock); forward = max(forward, clock - previous)
            previous = clock
        }
        XCTAssertNil(session.failure)
        XCTAssertEqual(session.finished, 1)
        XCTAssertLessThanOrEqual(backward, 0.05, "Clock stepped back")
        XCTAssertLessThanOrEqual(forward, 0.5, "Clock jumped ahead")
        XCTAssertEqual(session.player.duration, 12, accuracy: 0.2)
        let shown = frames()
        let drops = zip(shown, shown.dropFirst()).filter { $1.index < $0.index - 2 }
        XCTAssertEqual(drops.count, 2, "Pictures of two files alternate: \(drops.map { "\($0.0)->\($0.1)" })")
        XCTAssertGreaterThan(shown.count, Int(3 * Self.realLength * Self.fps * 0.9), "Pictures were lost")
    }
    func testLongFilesPlayInOrder() throws { try checkPlayback(headerDuration: true, cache: false) }
    func testLongFilesPlayInOrderCached() throws { try checkPlayback(headerDuration: true, cache: true) }
    func testLongFilesWithoutHeaderDurationPlayInOrder() throws { try checkPlayback(headerDuration: false, cache: false) }

    private func checkDurationUpdates(_ session: PlaybackSession) throws {
        let ready = try XCTUnwrap(session.readyDuration), updates = session.durationUpdates
        XCTAssertTrue(session.callbackThreadsAreMain)
        XCTAssertFalse(session.durationUpdatedBeforeReady)
        for (previous, update) in zip([ready] + updates.map(\.value), updates) {
            XCTAssertNotEqual(update.value, previous, "Reported without a change")
            XCTAssertEqual(update.value, update.property, accuracy: 0.001)
        }
        for (previous, next) in zip(updates, updates.dropFirst()) {
            XCTAssertGreaterThanOrEqual(next.uptime - previous.uptime, 0.49, "Reported too often")
        }
    }
    func testDurationUpdatesAreReportedWhilePlaying() throws {
        // Without header durations the total grows only while files are read.
        let session = try start(playlist(headerDuration: false), policy: .ffmpeg)
        try require(until(20) { session.finished > 0 || session.failure != nil }, "Did not finish")
        XCTAssertNil(session.failure)
        pump(0.6)
        try checkDurationUpdates(session)
        XCTAssertEqual(try XCTUnwrap(session.durationUpdates.last).value, 12, accuracy: 0.2)
        XCTAssertEqual(try XCTUnwrap(session.durationUpdates.last).value, session.player.duration, accuracy: 0.001)
    }
    func testDurationUpdatesAreReportedWhilePaused() throws {
        let session = PlaybackSession(url: try playlist(headerDuration: true), policy: .ffmpeg)
        sessions.append(session)
        session.onReady = { session.player.pause() }
        session.start()
        try require(until(10) { session.ready || session.failure != nil }, "Not ready")
        try require(until(3) { abs(session.player.duration - 12) < 0.2 }, "Duration was not updated: \(session.player.duration)")
        pump(0.6)
        try checkDurationUpdates(session)
        XCTAssertEqual(session.durationUpdates.last?.value ?? session.readyDuration ?? 0, session.player.duration, accuracy: 0.001)
    }
    func testStopDiscardsPendingDurationUpdate() throws {
        let session = PlaybackSession(url: try playlist(headerDuration: false), policy: .ffmpeg)
        sessions.append(session)
        session.start()
        try require(until(10) { !session.durationUpdates.isEmpty || session.failure != nil }, "No duration update")
        // Reading continues, so a newer total waits for its turn.
        try require(until(0.4) { session.player.duration > session.durationUpdates.last!.value + 0.01 }, "No newer duration")
        let count = session.durationUpdates.count
        session.stop()
        pump(0.8)
        XCTAssertEqual(session.durationUpdates.count, count)
    }
    func testFixedDurationIsNotReportedAgain() throws {
        let url = try SyntheticMedia.cached("fixed-duration.mp4") { try SyntheticMedia.write(.init(duration: 2), to: $0) }
        let session = try start(url, policy: .ffmpeg)
        try require(until(10) { session.finished > 0 || session.failure != nil }, "Did not finish")
        pump(0.6)
        XCTAssertTrue(session.durationUpdates.isEmpty, "\(session.durationUpdates)")
    }

    func testSeekUsesRealLengthsAfterUpdate() throws {
        let session = try start(playlist(headerDuration: true), policy: .ffmpeg)
        try require(until(3) { abs(session.player.duration - 12) < 0.2 }, "Duration was not updated: \(session.player.duration)")
        let frames = recordFrames(session)
        // Past the declared end of file 0, inside file 1, inside the last file,
        // then back: each target must show the picture at its real position.
        for (target, index) in [(3.0, 72), (5.0, 24), (11.0, 72), (7.5, 84), (0.5, 12)] {
            var completed: Bool?, count = 0
            session.player.seek(to: target) { completed = $0; count = frames().count }
            try require(until(8) { completed != nil && frames().count > count }, "Seek to \(target) did not finish")
            XCTAssertEqual(completed, true)
            let first = frames()[count]
            XCTAssertEqual(first.time, target, accuracy: 0.15)
            XCTAssertEqual(Double(first.index), Double(index), accuracy: 3, "Wrong picture at \(target)")
        }
    }

    func testTimelineMovesOnlyFilesAfterTheCurrentOne() {
        let timeline = FTIndependentTimeline(durations: [10, 10, 10])
        func read(_ file: Double, _ start: Double, _ end: Double, audio: Bool = false) -> Double? {
            timeline.offset(fileStart: file, packetStart: file + start, packetEnd: file + end, isAudio: audio)
        }
        XCTAssertEqual(read(0, 0, 1), 0)
        timeline.update(length: 12, at: 0)
        timeline.update(length: 8, at: 2) // Shorter than declared: keeps the declared boundary.
        XCTAssertEqual(timeline.duration, 32)
        XCTAssertEqual(read(0, 1, 2), 0, "The current file must not move")
        XCTAssertEqual(read(0, 10.5, 11), 0)
        // The header overstated file 0; its packets ended at 11.
        XCTAssertEqual(read(10, 0, 1), 1)
        XCTAssertEqual(timeline.duration, 31)
        timeline.update(length: 12, at: 0)
        XCTAssertEqual(timeline.duration, 31, "A late header must not override a file that was read")
        timeline.update(length: 13, at: 1)
        XCTAssertEqual(read(10, 1, 2), 1)
        XCTAssertEqual(read(20, 0, 1), 1, "Join uses the observed end, not the header")
        XCTAssertEqual(read(20, 9, 10.5), 1)
        timeline.finish()
        XCTAssertEqual(timeline.duration, 31.5)
        XCTAssertEqual(timeline.periods.map(\.start), [0, 11, 21])
    }

    func testTimelineKeepsSeekTargetWhenEarlierLengthsArriveLate() {
        let timeline = FTIndependentTimeline(durations: [10, 10, 10])
        XCTAssertEqual(timeline.seek(to: 15), 10, accuracy: 0.01)
        XCTAssertGreaterThan(timeline.seek(to: 15), 10, "The boundary itself may select the previous file")
        timeline.update(length: 14, at: 0)
        XCTAssertEqual(timeline.offset(fileStart: 10, packetStart: 10, packetEnd: 11, isAudio: false), 0)
        XCTAssertEqual(timeline.duration, 30)
        XCTAssertEqual(timeline.seek(to: 13), 0, accuracy: 0.01, "The next seek uses the real lengths")
        XCTAssertEqual(timeline.duration, 34)
        XCTAssertEqual(timeline.seek(to: 100), 20, accuracy: 0.01)
    }

    func testTimelineReportsOnlyRealDurationChanges() {
        let timeline = FTIndependentTimeline(durations: [10, 10])
        var reported: [Double] = []
        timeline.onDurationChange = { [unowned timeline] in reported.append(timeline.duration) }
        timeline.update(length: 8, at: 1)
        _ = timeline.offset(fileStart: 0, packetStart: 0, packetEnd: 1, isAudio: false)
        XCTAssertEqual(reported, [])
        timeline.update(length: 12, at: 1)
        timeline.update(length: 12, at: 1)
        XCTAssertEqual(reported, [22])
        _ = timeline.offset(fileStart: 0, packetStart: 10, packetEnd: 11, isAudio: false)
        XCTAssertEqual(reported, [22, 23])
    }

    func testTimelineDropsAudioFarPastItsFile() {
        let timeline = FTIndependentTimeline(durations: [10, 10])
        XCTAssertNotNil(timeline.offset(fileStart: 0, packetStart: 9, packetEnd: 10.5, isAudio: true))
        XCTAssertNil(timeline.offset(fileStart: 0, packetStart: 300, packetEnd: 301, isAudio: true))
        XCTAssertEqual(timeline.duration, 20.5)
        XCTAssertEqual(timeline.offset(fileStart: 10, packetStart: 10, packetEnd: 11, isAudio: false), 0.5)
    }

    func testHeaderDurationParsing() {
        func big(_ value: UInt64, _ count: Int) -> [UInt8] { (0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> UInt64(8 * $0)) } }
        func box(_ type: String, _ body: [UInt8], size: Int? = nil) -> [UInt8] { big(UInt64(size ?? body.count + 8), 4) + Array(type.utf8) + body }
        let zero = [UInt8](repeating: 0, count: 80)
        let version0 = box("mvhd", big(0, 12) + big(1000, 4) + big(31_530, 4) + zero)
        let version1 = box("mvhd", [1, 0, 0, 0] + big(0, 16) + big(90_000, 4) + big(2_700_000, 8) + zero)
        let type = box("ftyp", big(0, 24))
        XCTAssertEqual(MP4HeaderDurationProbe.parse(Data(type + box("moov", version0))), .duration(31.53))
        XCTAssertEqual(MP4HeaderDurationProbe.parse(Data(type + box("moov", version1))), .duration(30))
        XCTAssertEqual(MP4HeaderDurationProbe.parse(Data(type + box("mdat", zero, size: 5000))), .skip(5032))
        XCTAssertEqual(MP4HeaderDurationProbe.parse(Data(type + big(1, 4) + Array("mdat".utf8) + big(6_000_000_000, 8) + zero)), .skip(6_000_000_032))
        XCTAssertEqual(MP4HeaderDurationProbe.parse(Data(type + box("moov", box("mvhd", big(0, 12) + big(1000, 4) + big(0, 4) + zero)))), .unknown)
        XCTAssertEqual(MP4HeaderDurationProbe.parse(Data(type + box("moov", box("mvhd", big(0, 12) + big(0, 8) + zero)))), .unknown)
        XCTAssertEqual(MP4HeaderDurationProbe.parse(Data([UInt8](repeating: 0, count: 256))), .unknown)
        XCTAssertEqual(MP4HeaderDurationProbe.parse(Data()), .unknown)
    }
}
