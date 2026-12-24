import Foundation

/// Public positions of independent media files joined by the concat demuxer.
/// Concat places every file at its declared (EXTINF) start. When a file is longer
/// than declared, the next one would overlap it, so later files are moved by the
/// real lengths as those become known. The file being read keeps its position:
/// packets already delivered never need new timestamps.
final class FTIndependentTimeline {
    private let lock = NSLock()
    private let declared: [Double]
    private let declaredStarts: [Double]
    private var lengths: [Double]
    /// Files read to their end; a container header must not override them.
    private var measured: [Bool]
    /// The file being read and its public start. Others are placed around it.
    private var current = (index: 0, start: 0.0)
    private var observedEnd = 0.0
    private var end: Double
    private var durationObserver: (() -> Void)?

    init(durations: [Double]) {
        declared = durations; lengths = durations
        measured = Array(repeating: false, count: durations.count)
        var position = 0.0
        declaredStarts = durations.map { length in defer { position += length }; return position }
        end = position
    }

    var duration: Double { lock.withLock { end } }

    /// Called on the thread that changed the duration, outside the timeline's lock.
    var onDurationChange: (() -> Void)? {
        get { lock.withLock { durationObserver } }
        set { lock.withLock { durationObserver = newValue } }
    }
    private func change<T>(_ body: () -> T) -> T {
        let (result, observer) = lock.withLock { () -> (T, (() -> Void)?) in
            let previous = end, result = body()
            return (result, end != previous ? durationObserver : nil)
        }
        observer?()
        return result
    }

    /// Public start and end of every file.
    var periods: [(start: Double, end: Double)] {
        lock.withLock {
            var position = startLocked(0)
            return lengths.map { length in
                defer { position += length }
                return (max(0, position), max(0, position + length))
            }
        }
    }

    /// Applies a container's own duration. Only files after the current one move.
    func update(length: Double, at index: Int) {
        change {
            guard !measured[index] else { return }
            lengths[index] = max(declared[index], length, index == current.index ? observedEnd : 0)
            updateEndLocked()
        }
    }

    /// Selects the file containing a public position, using every known length,
    /// and returns a position inside that file on the concat demuxer's timeline.
    func seek(to time: Double) -> Double {
        change {
            var target = (index: 0, start: 0.0)
            while target.index < lengths.count - 1, time >= target.start + lengths[target.index] {
                target = (target.index + 1, target.start + lengths[target.index])
            }
            current = target; observedEnd = 0
            updateEndLocked()
            // Just inside the file: exactly at its boundary, timestamp rounding
            // can select the previous file and read its tail again.
            return declaredStarts[target.index]
                + min(FTPlayerSDKConfiguration.HLS.segmentSeekInset, declared[target.index] / 2)
        }
    }

    /// Returns the offset from the demuxer's timeline to the public one for a
    /// packet, or nil when audio leaps past the end of its file.
    func offset(fileStart: Double, packetStart: Double, packetEnd: Double, isAudio: Bool) -> Double? {
        change {
            let index = indexLocked(fileStart)
            if index != current.index {
                if index > current.index { settleLocked() }
                current = (index, startLocked(index)); observedEnd = 0
                updateEndLocked()
            }
            // Camera recordings can carry audio timestamped minutes past the
            // media. It must not push every later file by the same amount.
            if isAudio, packetStart - fileStart >= max(lengths[index], observedEnd) + FTPlayerSDKConfiguration.Demux.declaredEndTolerance { return nil }
            observedEnd = max(observedEnd, packetEnd - fileStart)
            if observedEnd > lengths[index] {
                end += observedEnd - lengths[index]
                lengths[index] = observedEnd
            }
            return current.start - fileStart
        }
    }

    /// The last file was read to its end.
    func finish() {
        change {
            guard current.index == lengths.count - 1 else { return }
            settleLocked(); updateEndLocked()
        }
    }

    private func settleLocked() {
        guard observedEnd > 0 else { return }
        lengths[current.index] = max(declared[current.index], observedEnd)
        measured[current.index] = true
    }
    private func startLocked(_ index: Int) -> Double {
        index >= current.index
            ? lengths[current.index..<index].reduce(current.start, +)
            : lengths[index..<current.index].reduce(current.start, -)
    }
    private func updateEndLocked() { end = lengths[current.index...].reduce(current.start, +) }
    /// The file whose declared start is nearest; EXTINF rounding differs slightly.
    private func indexLocked(_ start: Double) -> Int {
        var low = 0, high = declaredStarts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if declaredStarts[middle] <= start { low = middle } else { high = middle - 1 }
        }
        return low + 1 < declaredStarts.count && declaredStarts[low + 1] - start < start - declaredStarts[low] ? low + 1 : low
    }
}

/// Reads only the header of an MP4 to learn its real duration. Every failure is
/// ignored: playback keeps the declared duration until the file itself is read.
final class MP4HeaderDurationProbe {
    private let lock = NSLock()
    private var loaders: [ObjectIdentifier: HTTPByteRangeLoader] = [:]
    private var closed = false

    /// Completes with 0 when the header has no duration and nil when it cannot be read.
    func duration(of url: URL, completion: @escaping (Double?) -> Void) {
        read(url, at: 0, remaining: FTPlayerSDKConfiguration.HLS.maximumHeaderReads, completion: completion)
    }
    func close() {
        let active = lock.withLock { () -> [HTTPByteRangeLoader] in
            closed = true
            defer { loaders = [:] }
            return Array(loaders.values)
        }
        active.forEach { $0.invalidate() }
    }
    deinit { close() }

    private func read(_ url: URL, at offset: Int64, remaining: Int, completion: @escaping (Double?) -> Void) {
        let length = Int64(FTPlayerSDKConfiguration.HLS.headerReadBytes)
        let loader = HTTPByteRangeLoader(url: url, range: CachedRange(start: offset, end: offset + length - 1))
        let id = ObjectIdentifier(loader)
        guard lock.withLock({ () -> Bool in
            guard !closed else { return false }
            loaders[id] = loader
            return true
        }) else { loader.invalidate(); return }
        var block = Data()
        loader.onData = { data, _ in block.append(data) }
        loader.onComplete = { [weak self, weak loader] error in
            loader?.invalidate()
            guard let self, self.lock.withLock({ self.loaders.removeValue(forKey: id) != nil }) else { return }
            guard error == nil else { completion(nil); return }
            switch Self.parse(block) {
            case .duration(let value): completion(value)
            case .skip(let distance) where remaining > 1 && distance <= Int64.max - length - offset:
                self.read(url, at: offset + distance, remaining: remaining - 1, completion: completion)
            default: completion(0)
            }
        }
        loader.start(from: 0, to: nil)
    }

    enum Header: Equatable { case duration(Double), skip(Int64), unknown }

    /// Walks the boxes of a block that begins at a box boundary.
    static func parse(_ block: Data) -> Header {
        let bytes = [UInt8](block)
        func number(_ offset: Int, _ count: Int) -> UInt64? {
            guard offset + count <= bytes.count else { return nil }
            return bytes[offset..<offset + count].reduce(0) { $0 << 8 | UInt64($1) }
        }
        var offset = 0
        while true {
            guard let shortSize = number(offset, 4), let type = number(offset + 4, 4) else { return offset > 0 ? .skip(Int64(offset)) : .unknown }
            if type == 0x6D6F_6F76 { offset += 8; continue } // moov: enter it
            if type == 0x6D76_6864 { // mvhd
                let long = number(offset + 8, 1) == 1
                guard let scale = number(offset + (long ? 28 : 20), 4), let length = number(offset + (long ? 32 : 24), long ? 8 : 4) else {
                    return offset > 0 ? .skip(Int64(offset)) : .unknown
                }
                let seconds = Double(length) / Double(scale)
                return seconds > 0 && seconds < FTPlayerSDKConfiguration.HLS.maximumSegmentDuration ? .duration(seconds) : .unknown
            }
            guard let size = shortSize == 1 ? number(offset + 8, 8) : shortSize else { return offset > 0 ? .skip(Int64(offset)) : .unknown }
            guard size >= 8, size < UInt64(Int64.max) - UInt64(offset) else { return .unknown }
            if UInt64(offset) + size >= UInt64(bytes.count) { return .skip(Int64(offset) + Int64(size)) }
            offset += Int(size)
        }
    }
}
