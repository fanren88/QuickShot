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
enum StitchOutcome {
    case appended(Int)   // 追加的新内容高度（全分辨率像素）
    case jumped          // 无匹配但画面大幅变化 → 整帧追加
    case skipped         // 无新增内容
}

/// 滚动长截图拼接器：相邻帧条带匹配 → 计算滚动偏移 → 追加新内容切片
final class Stitcher {

    private(set) var slices: [CGImage] = []
    private(set) var totalHeight = 0
    private var prevGray: GrayImage?

    /// 匹配用灰度下采样比例
    let matchScale: CGFloat

    init(matchScale: CGFloat = 0.5) {
        self.matchScale = matchScale
    }

    var segmentCount: Int { slices.count }

    func reset() {
        slices.removeAll()
        totalHeight = 0
        prevGray = nil
    }

    /// 追加一帧。返回本次拼接结果。
    func append(_ frame: CGImage) -> StitchOutcome {
        guard let gray = GrayImage(cgImage: frame, scale: matchScale) else { return .skipped }
        defer { prevGray = gray }

        // 首帧：作为底图
        guard let prev = prevGray else {
            slices.append(frame)
            totalHeight += frame.height
            return .appended(frame.height)
        }

        // 画面基本没变（没滚动）
        let wholeDiff = Stitcher.meanDiff(prev, gray, rowStride: 4, colStride: 4)
        if wholeDiff < 3 {
            return .skipped
        }

        // 寻找滚动偏移
        let stripHeight = min(28, gray.height - 2)
        if stripHeight > 4, gray.width == prev.width, gray.height == prev.height {
            let offset = Stitcher.findScroll(prev: prev, cur: gray, stripHeight: stripHeight)
            if offset > 0 {
                let dFull = Int(CGFloat(offset) / matchScale)
                let cropY = frame.height - dFull
                if cropY >= 2, dFull >= 2,
                   let slice = frame.cropping(to: CGRect(x: 0, y: cropY, width: frame.width, height: dFull)) {
                    slices.append(slice)
                    totalHeight += dFull
                    return .appended(dFull)
                }
            }
        }

        // 无匹配：大幅变化（跳变）则整帧追加，否则视为噪声跳过
        if wholeDiff > 25 {
            slices.append(frame)
            totalHeight += frame.height
            return .jumped
        }
        return .skipped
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

    /// 在 prev 中寻找 cur 顶部条带的位置。返回滚动像素数（下采样坐标），-1 = 无匹配。
    static func findScroll(prev: GrayImage, cur: GrayImage, stripHeight: Int) -> Int {
        let maxD = min(cur.height - stripHeight, 4000)
        guard maxD >= 2 else { return -1 }

        // 粗搜（步长 3）
        var bestD = -1
        var bestNorm = Int.max
        var d = 2
        while d <= maxD {
            let norm = stripMeanDiff(cur, 0, prev, d, stripHeight)
            if norm < bestNorm {
                bestNorm = norm
                bestD = d
            }
            d += 3
        }
        // 细搜（±3 范围步长 1）
        if bestD > 2 {
            let lo = max(2, bestD - 3)
            let hi = min(maxD, bestD + 3)
            var dd = lo
            while dd <= hi {
                let norm = stripMeanDiff(cur, 0, prev, dd, stripHeight)
                if norm < bestNorm {
                    bestNorm = norm
                    bestD = dd
                }
                dd += 1
            }
        }
        // 阈值：真正匹配的平均每像素灰度差应很小（文字静态区域 <3，密集文字 ±1px 偏移 ~10-20）
        return bestNorm <= 10 ? bestD : -1
    }

    /// cur 顶部条带与 prev 从 bTop 开始的条带的平均灰度差
    static func stripMeanDiff(_ a: GrayImage, _ aTop: Int, _ b: GrayImage, _ bTop: Int, _ height: Int) -> Int {
        guard a.width == b.width else { return Int.max }
        var sum = 0
        var count = 0
        let width = a.width
        var y = 0
        while y < height {
            let aRow = (aTop + y) * width
            let bRow = (bTop + y) * width
            var x = 0
            while x < width {
                let diff = Int(a.bytes[aRow + x]) - Int(b.bytes[bRow + x])
                sum += diff < 0 ? -diff : diff
                x += 2
                count += 1
            }
            y += 2
        }
        return count == 0 ? Int.max : sum / count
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
