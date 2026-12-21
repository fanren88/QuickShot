import AppKit
import CoreGraphics

/// 下采样的 8 位灰度图（用于帧间匹配）
struct GrayImage {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    init?(cgImage: CGImage, scale: CGFloat) {
        let w = max(8, Int((CGFloat(cgImage.width) * scale).rounded()))
        let h = max(8, Int((CGFloat(cgImage.height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2) else { return nil }
        guard let ctx = CGContext(data: nil,
                                   width: w,
                                   height: h,
                                   bitsPerComponent: 8,
                                   bytesPerRow: w,
                                   space: space,
                                   bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        let pointer = data.bindMemory(to: UInt8.self, capacity: w * h)
        self.bytes = Array(UnsafeBufferPointer(start: pointer, count: w * h))
        self.width = w
        self.height = h
    }
}

/// 拼接结果
enum StitchOutcome: Equatable {
    case appended(Int)   // 追加的新内容高度（全分辨率像素）
    case jumped          // 滚动过快无匹配，整帧兜底（可能有内容缺失/重复，提示用户放慢）
    case skipped         // 无新增内容（锚点保留，等待滚动量积累）
}

/// 滚动长截图拼接器（actor：匹配计算在后台线程执行，不阻塞 UI）
///
/// 算法（对齐市面主流滚动截图工具的思路：高频采集 + 重叠区匹配）：
/// 1. 「锚点帧」机制：滚动量不足时锚点不动，位移随时间积累到可匹配——
///    修复触控板慢速平滑滚动（每帧 1-2px）时内容悄悄丢失的问题
/// 2. 行亮度投影 + 限定范围相关搜索：文本行是强周期性图案，
///    全范围搜索会误匹配到「差一行」的位置，导致整行文字被跳过/重复
/// 3. 粗匹配（0.5x）后用全分辨率 ±4px 精修：下采样取整的 ±2px 误差
///    正是文字行被切成上下两半的元凶
actor Stitcher {

    private(set) var slices: [CGImage] = []
    private(set) var totalHeight = 0

    private var anchorGray: GrayImage?
    private var anchorFrame: CGImage?
    private var anchorProfile: [Int] = []

    /// 匹配用灰度下采样比例
    static let matchScale: CGFloat = 0.5
    /// 单帧可识别的最大滚动量（下采样像素）：超过判定为甩动
    private static let maxCoarseScroll = 320
    /// 最小可追加高度（全分辨率像素），低于此保留锚点等待积累
    private static let minAppendHeight = 3

    func reset() {
        slices.removeAll()
        totalHeight = 0
        anchorGray = nil
        anchorFrame = nil
        anchorProfile = []
    }

    var segmentCount: Int { slices.count }

    /// 追加一帧
    func append(_ frame: CGImage) -> StitchOutcome {
        guard let gray = GrayImage(cgImage: frame, scale: Self.matchScale) else { return .skipped }

        // 首帧：作为底图
        guard let anchor = anchorGray, let anchorFrame else {
            setAnchor(gray: gray, frame: frame)
            slices.append(frame)
            totalHeight += frame.height
            return .appended(frame.height)
        }

        // 画面相对锚点基本没动：保留锚点（慢滚时位移会在后续帧里积累）
        let diff = Self.meanDiff(anchor, gray, rowStride: 4, colStride: 4)
        if diff < 3 { return .skipped }

        // 粗匹配（行投影相关，限定搜索范围）
        guard let coarse = Self.findScrollCoarse(anchorProfile: anchorProfile,
                                                 anchor: anchor,
                                                 cur: gray) else {
            // 无匹配且画面大变：滚动过快，整帧兜底并重置锚点
            if diff > 25 {
                setAnchor(gray: gray, frame: frame)
                slices.append(frame)
                totalHeight += frame.height
                return .jumped
            }
            // 中等变化无匹配：保留锚点，等待滚动量积累
            return .skipped
        }

        // 全分辨率精修（±4px），消除下采样取整误差
        let estFull = Int((CGFloat(coarse) / Self.matchScale).rounded())
        let dFull = Self.refineOffset(estFull: estFull, anchor: anchorFrame, cur: frame)
        guard dFull >= Self.minAppendHeight else { return .skipped }

        let cropY = frame.height - dFull
        guard cropY >= 2,
              let slice = frame.cropping(to: CGRect(x: 0, y: cropY, width: frame.width, height: dFull)) else {
            return .skipped
        }
        setAnchor(gray: gray, frame: frame)
        slices.append(slice)
        totalHeight += dFull
        return .appended(dFull)
    }

    private func setAnchor(gray: GrayImage, frame: CGImage) {
        anchorGray = gray
        anchorFrame = frame
        anchorProfile = Self.rowProfile(gray)
    }

    /// 合成最终长图
    func composeImage() -> CGImage? {
        guard let first = slices.first, totalHeight > 0 else { return nil }
        let width = first.width
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil,
                                   width: width,
                                   height: totalHeight,
                                   bitsPerComponent: 8,
                                   bytesPerRow: 0,
                                   space: space,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        var y = totalHeight
        for slice in slices {
            y -= slice.height
            ctx.draw(slice, in: CGRect(x: 0, y: CGFloat(y), width: CGFloat(slice.width), height: CGFloat(slice.height)))
        }
        return ctx.makeImage()
    }

    // MARK: - 匹配算法

    /// 每行亮度均值特征（对文本行的周期性信号极其敏感，计算量小）
    static func rowProfile(_ g: GrayImage) -> [Int] {
        var profile = [Int](repeating: 0, count: g.height)
        for y in 0..<g.height {
            let row = y * g.width
            var sum = 0
            var x = 0
            while x < g.width {
                sum += Int(g.bytes[row + x])
                x += 2
            }
            profile[y] = sum
        }
        return profile
    }

    /// 在锚点行投影中定位当前帧顶部条带的位置（限定范围，防周期性误匹配）
    static func findScrollCoarse(anchorProfile: [Int], anchor: GrayImage, cur: GrayImage) -> Int? {
        guard anchor.width == cur.width,
              anchor.height == cur.height,
              anchorProfile.count == anchor.height else { return nil }
        let strip = min(40, cur.height - 4)
        guard strip >= 8 else { return nil }
        let curProfile = rowProfile(cur)
        let maxD = min(cur.height - strip, Self.maxCoarseScroll)
        guard maxD >= 3 else { return nil }
        let rowSamples = max(1, cur.width / 2)

        var bestD = -1
        var bestCost = Int.max
        var d = 3
        while d <= maxD {
            var sum = 0
            for y in 0..<strip {
                let diff = anchorProfile[d + y] - curProfile[y]
                sum += diff < 0 ? -diff : diff
            }
            if sum < bestCost {
                bestCost = sum
                bestD = d
            }
            d += 1
        }
        // 阈值：真正的匹配每采样像素灰度差应很小
        let perPixel = bestCost / (strip * rowSamples)
        guard bestD >= 0, perPixel <= 6 else { return nil }
        return bestD
    }

    /// 全分辨率精修：在 estFull ±4 内用小块灰度 SAD 找最佳偏移
    static func refineOffset(estFull: Int, anchor: CGImage, cur: CGImage) -> Int {
        let margin = 4
        let window = min(56, min(anchor.height, cur.height))
        let stripH = window - 2 * margin
        guard stripH >= 16, estFull >= margin,
              anchor.height >= estFull + stripH + margin else { return estFull }

        guard let anchorCrop = anchor.cropping(to: CGRect(x: 0, y: estFull - margin,
                                                          width: anchor.width, height: window)),
              let curCrop = cur.cropping(to: CGRect(x: 0, y: 0, width: cur.width, height: window)),
              let aG = GrayImage(cgImage: anchorCrop, scale: 1.0),
              let cG = GrayImage(cgImage: curCrop, scale: 1.0) else { return estFull }

        var bestCost = Int.max
        var bestK = 0
        for k in 0...(2 * margin) {
            var sum = 0
            for y in 0..<stripH {
                let aRow = (k + y) * aG.width
                let cRow = y * cG.width
                var x = 0
                while x < aG.width {
                    let diff = Int(aG.bytes[aRow + x]) - Int(cG.bytes[cRow + x])
                    sum += diff < 0 ? -diff : diff
                    x += 4
                }
            }
            if sum < bestCost {
                bestCost = sum
                bestK = k
            }
        }
        return estFull - margin + bestK
    }

    /// 整帧平均差（稀疏采样）
    static func meanDiff(_ a: GrayImage, _ b: GrayImage, rowStride: Int, colStride: Int) -> Int {
        guard a.width == b.width, a.height == b.height else { return Int.max }
        var sum = 0
        var count = 0
        var y = 0
        while y < a.height {
            let ra = y * a.width
            let rb = y * b.width
            var x = 0
            while x < a.width {
                let diff = Int(a.bytes[ra + x]) - Int(b.bytes[rb + x])
                sum += diff < 0 ? -diff : diff
                x += colStride
                count += 1
            }
            y += rowStride
        }
        return count == 0 ? Int.max : sum / count
    }
}
