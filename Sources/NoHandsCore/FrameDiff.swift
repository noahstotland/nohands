import Foundation
import CoreGraphics

// The frame difference of live view (plans V3 and V4): what changed between two frames of one display, from their
// luma planes only. Pure, so the keyframe choice and the action check are table tested with synthetic frames.

/// A frame's luma reduced to the mean of each 8 by 8 pixel cell: 16 KB for a 1288 by 805 frame, so it can be kept
/// for every frame the keyframe set looks at without keeping the frame.
public struct LumaThumb: Sendable, Equatable {
    public static let cell = 8
    /// The frame's size in pixels.
    public let width: Int
    public let height: Int
    /// Cells across and down (a partial cell at the right or bottom edge counts as one).
    public let columns: Int
    public let rows: Int
    public let cells: [UInt8]

    /// From a packed luma plane (`width` bytes a row, `height` rows); a plane too short is read as far as it goes.
    public init(width: Int, height: Int, luma: Data) {
        let w = max(1, width), h = max(1, height), c = Self.cell
        let columns = (w + c - 1) / c, rows = (h + c - 1) / c
        var sums = [Int](repeating: 0, count: columns * rows)
        var counts = [Int](repeating: 0, count: columns * rows)
        luma.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            let usable = min(h, raw.count / w)
            for y in 0..<usable {
                let row = base + y * w, cellRow = (y / c) * columns
                for x in 0..<w {
                    sums[cellRow + x / c] += Int(row[x])
                    counts[cellRow + x / c] += 1
                }
            }
        }
        self.width = w; self.height = h; self.columns = columns; self.rows = rows
        self.cells = zip(sums, counts).map { $1 == 0 ? 0 : UInt8($0 / $1) }
    }
}

/// Which tiles (3 by 3 cells, 24 pixels) differ between two thumbnails of the same size.
public struct ChangeMap: Sendable, Equatable {
    public let columns: Int
    public let rows: Int
    public var tiles: [Bool]

    public init(columns: Int, rows: Int, tiles: [Bool]) { self.columns = columns; self.rows = rows; self.tiles = tiles }

    public var count: Int { tiles.reduce(0) { $0 + ($1 ? 1 : 0) } }

    /// The tiles in both maps.
    public func intersection(_ other: ChangeMap) -> ChangeMap {
        ChangeMap(columns: columns, rows: rows, tiles: zip(tiles, other.tiles).map { $0 && $1 })
    }

    /// The changed tiles that are not `masked` and lie in a group (touching, diagonals included) of at least
    /// `minRegion` tiles: a caret, a clock digit or a spinner is one or two tiles and drops out here.
    public func significant(masked: [Bool]? = nil, minRegion: Int = FrameDiff.minRegion) -> ChangeMap {
        var live = tiles
        if let masked, masked.count == live.count { for i in live.indices where masked[i] { live[i] = false } }
        var kept = [Bool](repeating: false, count: live.count)
        var seen = [Bool](repeating: false, count: live.count)
        for start in live.indices where live[start] && !seen[start] {
            var group = [start], stack = [start]
            seen[start] = true
            while let i = stack.popLast() {
                let (x, y) = (i % columns, i / columns)
                for dy in -1...1 { for dx in -1...1 {
                    let (nx, ny) = (x + dx, y + dy)
                    guard nx >= 0, ny >= 0, nx < columns, ny < rows else { continue }
                    let j = ny * columns + nx
                    if live[j], !seen[j] { seen[j] = true; stack.append(j); group.append(j) }
                } }
            }
            if group.count >= minRegion { for i in group { kept[i] = true } }
        }
        return ChangeMap(columns: columns, rows: rows, tiles: kept)
    }

    /// The bounding box of the changed tiles in frame pixels, or nil when none changed.
    public func bounds(width: Int, height: Int) -> CGRect? {
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for i in tiles.indices where tiles[i] {
            let (x, y) = (i % columns, i / columns)
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        }
        guard maxX >= 0 else { return nil }
        let t = FrameDiff.tilePixels
        let x0 = minX * t, y0 = minY * t
        return CGRect(x: x0, y: y0, width: min(width, (maxX + 1) * t) - x0, height: min(height, (maxY + 1) * t) - y0)
    }

    /// The tile indices that overlap `rect` (frame pixels).
    public func tiles(in rect: CGRect) -> [Int] {
        let t = CGFloat(FrameDiff.tilePixels)
        guard !rect.isNull, rect.width > 0, rect.height > 0 else { return [] }
        let x0 = max(0, Int(rect.minX / t)), y0 = max(0, Int(rect.minY / t))
        let x1 = min(columns - 1, Int((rect.maxX - 0.001) / t)), y1 = min(rows - 1, Int((rect.maxY - 0.001) / t))
        guard x0 <= x1, y0 <= y1 else { return [] }
        return (y0...y1).flatMap { y in (x0...x1).map { y * columns + $0 } }
    }
}

public enum FrameDiff {
    /// A cell's mean luma must move this much (of 255) for the cell to count as changed. A capture is lossless, so
    /// there is no noise to rise above; this ignores anti-aliasing shimmer and a one-pixel caret's faint share.
    public static let cellThreshold = 10
    /// Cells a side in a tile: 24 pixels at the capture size.
    public static let tileCells = 3
    public static var tilePixels: Int { tileCells * LumaThumb.cell }
    /// The smallest group of changed tiles that counts (a short tooltip is three tiles; a caret one or two).
    public static let minRegion = 3

    /// The tiles that differ between `a` and `b`; nil when they are not the same size (another display, a new mode).
    public static func changes(_ a: LumaThumb, _ b: LumaThumb) -> ChangeMap? {
        guard a.columns == b.columns, a.rows == b.rows else { return nil }
        let k = tileCells
        let columns = (a.columns + k - 1) / k, rows = (a.rows + k - 1) / k
        var tiles = [Bool](repeating: false, count: columns * rows)
        for cy in 0..<a.rows {
            let tileRow = (cy / k) * columns
            for cx in 0..<a.columns {
                let i = cy * a.columns + cx
                if abs(Int(a.cells[i]) - Int(b.cells[i])) >= cellThreshold { tiles[tileRow + cx / k] = true }
            }
        }
        return ChangeMap(columns: columns, rows: rows, tiles: tiles)
    }
}

/// Tiles that keep changing (video, a spinner, a progress bar, a blinking caret): changed in at least `busyCount` of
/// the last `window` frame-to-frame differences. A toast changes its tiles twice (in, out) plus a few frames of
/// animation, so it is never busy. The capture only delivers a frame when something changed, so the window is the
/// last 30 changes, not the last 3 seconds.
public struct ChurnMask: Sendable, Equatable {
    public static let window = 30
    public static let busyCount = 8

    private var recent: [[Bool]] = []
    private var counts: [Int] = []
    /// Every tile that was busy at any point since `resetSeen`: a video that started mid-interval is masked out of
    /// the frames taken before it was recognised, too.
    public private(set) var seen: [Bool] = []

    public init() {}

    public mutating func add(_ map: ChangeMap) {
        if counts.count != map.tiles.count { self = ChurnMask(); counts = Array(repeating: 0, count: map.tiles.count); seen = Array(repeating: false, count: map.tiles.count) }
        recent.append(map.tiles)
        for i in map.tiles.indices where map.tiles[i] { counts[i] += 1 }
        if recent.count > Self.window {
            let old = recent.removeFirst()
            for i in old.indices where old[i] { counts[i] -= 1 }
        }
        for i in counts.indices where counts[i] >= Self.busyCount { seen[i] = true }
    }

    /// The tiles busy now.
    public var busy: [Bool] { counts.map { $0 >= Self.busyCount } }

    /// Forgets which tiles were busy before now (a turn boundary); tiles busy now stay masked.
    public mutating func resetSeen() { seen = busy }
}
