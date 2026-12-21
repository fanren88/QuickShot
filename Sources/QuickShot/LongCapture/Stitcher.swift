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
    case jumped          // 滚动过快/画面剧变的兜底追加（可能有缺失，提示放慢）
    case skipped         // 无新增内容（锚点保留，滚动量会在后续帧积累）
}

/// 滚动长截图拼接器（actor：匹配计算在后台线程执行，不阻塞 UI）
///
/// 架构对齐市面主流实现的共识（调研 ShareX / ScrollSnap / scrollshot / wayscrollshot）：
/// 「候选提名 → 独立验证 → 失败容错」，任何一帧没有高置信度证据就不拼接。
///
/// 流程：
/// 1. 行亮度投影只做「候选提名」（top-3 峰值），不直接拍板——
///    纯文本行的投影有周期性自相关峰，单一峰值不可信
/// 2. 每个候选做三列独立像素验证：三列各自的最佳偏移必须一致（±1），
///    每列丢弃最差 1/3 的行（容忍光标闪烁/hover 高亮等局部动画）
/// 3. 验证不过 → 保留锚点跳帧（ScrollSnap hasUnmatchedFrame 机制），
///    下一帧对旧锚点配准可自然「追上」——宁可少拼一帧，不可错拼一行
/// 4. 纯色行（空白/分隔线）不作为匹配证据（ShareX FindBlankRows）
/// 5. 吸顶/固定区（帧间同位置完全一致的行）自动剔除出证据
/// 6. 切割点做缝合线选择：在重叠区找两帧渲染最一致的行下刀（scrollshot find_seam）
actor Stitcher {

    private(set) var slices: [CGImage] = []
    private(set) var totalHeight = 0

    // 锚点状态
    private var anchorFrame: CGImage?
    private var anchorGray: GrayImage?
    private var anchorProfile: [Int] = []
    private var anchorRowInfo: [Bool] = []   // true = 行有信息量（非纯色）

    /// 连续验证失败计数（极端场景降级 best-effort 用）
    private var verifyFailures = 0

    /// 匹配用灰度下采样比例（0.5 = Retina 2x 物理像素 → 逻辑像素）
    static let matchScale: CGFloat = 0.5

    // ---- 常量（多数取自 ScrollSnap / ShareX PR#9200 的成熟调参）----
    /// 单帧最大可识别滚动量（0.5x 像素），超过判定为甩动
    private static let maxCoarseScroll = 320
    /// 低于此滚动量（全分辨率像素）保留锚点，等滚动积累
    private static let minAppendHeight = 4
    /// 粗匹配每像素平均差上限
    private static let profileCostLimit = 8
    /// 列验证：严格 / 宽松两档阈值（宽松档容忍亚像素平滑滚动）
    private static let bandCostStrict = 8
    private static let bandCostRelaxed = 16
    /// 三列最佳偏移一致容差（0.5x 像素）
    private static let bandAgreement = 1
    /// 最少有效证据行（采样后）
    private static let minEvidenceRows = 8
    /// 缝合线搜索范围（全分辨率像素，偶数步进对齐 0.5x 网格）
    private static let seamSearch = 12
    /// 行内最大最小亮度差低于此值 = 纯色行（无匹配信息量）
    private static let informativeVarLimit = 4
    /// 连续验证失败达到此数 → 降级 best-effort（对齐 ShareX bestGuess）
    private static let bestEffortAfterFailures = 16

    func reset() {
        slices.removeAll()
        totalHeight = 0
        anchorFrame = nil
        anchorGray = nil
        anchorProfile = []
        anchorRowInfo = []
        verifyFailures = 0
    }

    var segmentCount: Int { slices.count }

    // MARK: - 主流程

    func append(_ frame: CGImage) -> StitchOutcome {
        guard let gray = GrayImage(cgImage: frame, scale: Self.matchScale) else { return .skipped }
        let curRowInfo = Self.informativeRows(gray)

        // 首帧：作为底图
        guard let anchorG = anchorGray, let anchorF = anchorFrame else {
            setAnchor(frame: frame, gray: gray)
            slices.append(frame)
            totalHeight += frame.height
            return .appended(frame.height)
        }

        // 与锚点相比基本没动：保留锚点（慢滚的位移会在后续帧积累）
        let diff = Self.meanDiff(anchorG, gray, rowStride: 4, colStride: 4)
        if diff < 3 { return .skipped }

        // 吸顶/固定区掩码：帧间同位置完全一致的行不作为证据
        let sticky = Self.stickyMask(anchor: anchorG, cur: gray)

        // 候选提名：加权行投影相关 → top-3 局部峰值
        let curProfile = Self.rowProfile(gray)
        let candidates = Self.findCandidates(anchorProfile: anchorProfile,
                                             anchorInfo: anchorRowInfo,
                                             curProfile: curProfile,
                                             curInfo: curRowInfo,
                                             sticky: sticky)

        guard let first = candidates.first else {
            // 无候选：先排除「向上回滚」（内容回到锚点上方），回滚只跳帧不拼接
            if Self.matchesScrolledBack(anchor: anchorG, cur: gray) { return .skipped }
            // 内容剧变（一帧滚过整个选区）：整帧兜底 + 重置锚点
            if diff > 25 {
                verifyFailures = 0
                setAnchor(frame: frame, gray: gray)
                slices.append(frame)
                totalHeight += frame.height
                return .jumped
            }
            return .skipped
        }

        // 独立验证：严格档 → 宽松档逐候选裁决；（连续失败后）best-effort 兜底
        var accepted: Int?
        for candidate in candidates {
            if let strict = Self.verifyByBands(anchor: anchorG, cur: gray,
                                               anchorInfo: anchorRowInfo, curInfo: curRowInfo,
                                               sticky: sticky, coarse: candidate.offset,
                                               costLimit: Self.bandCostStrict) {
                accepted = strict
                break
            }
        }
        if accepted == nil {
            for candidate in candidates {
                if let relaxed = Self.verifyByBands(anchor: anchorG, cur: gray,
                                                    anchorInfo: anchorRowInfo, curInfo: curRowInfo,
                                                    sticky: sticky, coarse: candidate.offset,
                                                    costLimit: Self.bandCostRelaxed) {
                    accepted = relaxed
                    break
                }
            }
        }

        if accepted == nil {
            verifyFailures += 1
            guard verifyFailures >= Self.bestEffortAfterFailures, candidates.count > 0 else {
                return .skipped   // 保留锚点，等待滚动量积累/画面稳定
            }
            // 降级 best-effort：用最优候选硬拼一次并重置计数（ShareX bestGuess 策略）
            accepted = first.offset
        }
        verifyFailures = 0

        // 全分辨率 ±4 精修（消除 0.5x 网格的量化误差）
        let estFull = Int((CGFloat(accepted!) / Self.matchScale).rounded())
        let dFull = Self.refineFull(est: estFull, anchor: anchorF, cur: frame)
        guard dFull >= Self.minAppendHeight, frame.height - dFull >= 2 else { return .skipped }

        // 缝合线选择：切割点附近找两帧渲染最一致的行（藏住亚像素差异）
        let cut = Self.selectSeam(anchorG: anchorG, curG: gray, dFull: dFull, frameHeight: frame.height)
        guard let slice = frame.cropping(to: CGRect(x: 0, y: cut,
                                                    width: frame.width, height: frame.height - cut)) else {
            return .skipped
        }

        setAnchor(frame: frame, gray: gray)
        slices.append(slice)
        totalHeight += slice.height
        return .appended(slice.height)
    }

    private func setAnchor(frame: CGImage, gray: GrayImage) {
        anchorFrame = frame
        anchorGray = gray
        anchorProfile = Self.rowProfile(gray)
        anchorRowInfo = Self.informativeRows(gray)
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

    // MARK: - 特征提取

    /// 每行亮度均值（匹配的主特征）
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

    /// 行信息量标记：行内亮度差 ≤ informativeVarLimit 的纯色行（空白/分隔线）
    /// 在任何偏移下都可能匹配，不能作为证据（ShareX FindBlankRows 的投影版）
    static func informativeRows(_ g: GrayImage) -> [Bool] {
        var info = [Bool](repeating: false, count: g.height)
        for y in 0..<g.height {
            let row = y * g.width
            var minV = 255
            var maxV = 0
            var x = 0
            while x < g.width {
                let v = Int(g.bytes[row + x])
                if v < minV { minV = v }
                if v > maxV { maxV = v }
                if maxV - minV > informativeVarLimit { break }
                x += 3
            }
            info[y] = (maxV - minV) > informativeVarLimit
        }
        return info
    }

    /// 吸顶/固定区掩码：帧间「同位置」逐行采样完全一致 → 该行不随内容滚动（sticky
    /// header/footer），从匹配证据中剔除，防止固定区在偏移 0 处制造伪峰值
    static func stickyMask(anchor: GrayImage, cur: GrayImage) -> [Bool] {
        guard anchor.width == cur.width, anchor.height == cur.height else {
            return [Bool](repeating: false, count: cur.height)
        }
        var mask = [Bool](repeating: false, count: cur.height)
        let limit = max(4, cur.height / 4)
        for y in 0..<cur.height where y < limit || y >= cur.height - limit {
            let aRow = y * anchor.width
            let cRow = y * cur.width
            var same = true
            var x = 0
            while x < cur.width {
                if anchor.bytes[aRow + x] != cur.bytes[cRow + x] {
                    same = false
                    break
                }
                x += 3
            }
            mask[y] = same
        }
        return mask
    }

    // MARK: - 候选提名（加权行投影相关）

    /// 返回 top-3 候选偏移（0.5x 像素），按粗匹配成本升序。
    /// 纯色行与 sticky 行不计入证据；证据不足的偏移成本记为无穷。
    static func findCandidates(anchorProfile: [Int], anchorInfo: [Bool],
                               curProfile: [Int], curInfo: [Bool],
                               sticky: [Bool]) -> [(offset: Int, cost: Int)] {
        let gh = curProfile.count
        guard anchorProfile.count == gh, anchorInfo.count == gh, gh > 16 else { return [] }
        let maxD = min(gh - minEvidenceRows, maxCoarseScroll)
        guard maxD >= 3 else { return [] }

        var minima: [(offset: Int, cost: Int)] = []
        var prevCost = Int.max
        var prevPrevCost = Int.max
        var d = 3
        while d <= maxD {
            var sum = 0
            var n = 0
            var y = 0
            while y < gh - d {
                if curInfo[y], anchorInfo[y + d], !sticky[y] {
                    let delta = anchorProfile[y + d] - curProfile[y]
                    sum += delta < 0 ? -delta : delta
                    n += 1
                    if n >= 48 { break }
                }
                y += 1
            }
            let cost = n >= minEvidenceRows ? sum / n : Int.max
            // 局部极小值（含平台取首个）
            if prevCost < prevPrevCost, prevCost <= cost, prevCost <= profileCostLimit {
                minima.append((d - 1, prevCost))
            }
            prevPrevCost = prevCost
            prevCost = cost
            d += 1
        }
        if prevCost < prevPrevCost, prevCost <= profileCostLimit {
            minima.append((maxD, prevCost))
        }

        // 按成本排序，去邻近（间隔 ≤8 视为同一峰），取前 3
        minima.sort { $0.cost < $1.cost }
        var result: [(offset: Int, cost: Int)] = []
        for candidate in minima {
            if result.allSatisfy({ abs($0.offset - candidate.offset) > 8 }) {
                result.append(candidate)
                if result.count == 3 { break }
            }
        }
        return result
    }

    /// 回滚检测：当前帧是否是锚点内容「向上滚回去」的结果（cur[y] ≈ anchor[y-k]）。
    /// 回滚时直接跳帧——不拼接，锚点保持最低点。
    static func matchesScrolledBack(anchor: GrayImage, cur: GrayImage) -> Bool {
        guard anchor.width == cur.width, anchor.height == cur.height else { return false }
        let gw = cur.width
        let gh = cur.height
        var k = 3
        while k <= min(120, gh / 3) {
            var sum = 0
            var n = 0
            var y = k
            while y < gh {
                let aRow = (y - k) * gw
                let cRow = y * gw
                var x = 0
                while x < gw {
                    let delta = Int(anchor.bytes[aRow + x]) - Int(cur.bytes[cRow + x])
                    sum += delta < 0 ? -delta : delta
                    x += 6
                    n += 1
                }
                y += 4
            }
            if n > 0, sum / n <= bandCostStrict { return true }
            k += 3
        }
        return false
    }

    // MARK: - 三列独立验证（ScrollSnap 式裁决）

    /// 在 coarse ±3 范围内，三条竖带各自求最佳偏移与成本；
    /// 通过条件：三列成本 ≤ costLimit 且三列偏移极差 ≤ bandAgreement。
    /// 每列丢弃最差 1/3 的行（容忍光标闪烁/hover/局部动画）。
    /// 返回采纳的偏移（0.5x 像素），失败返回 nil。
    static func verifyByBands(anchor: GrayImage, cur: GrayImage,
                             anchorInfo: [Bool], curInfo: [Bool], sticky: [Bool],
                             coarse: Int, costLimit: Int) -> Int? {
        let gw = cur.width
        let gh = cur.height
        guard anchor.width == gw, anchor.height == gh else { return nil }

        let bandWidth = max(8, gw / 12)
        let centers = [gw / 4, gw / 2, gw * 3 / 4]

        var bandOffsets: [Int] = []
        var maxBandCost = 0
        for center in centers {
            let x0 = max(0, center - bandWidth / 2)
            let x1 = min(gw, center + bandWidth / 2)
            var bestCost = Int.max
            var bestOffset = Int.max
            for o in max(1, coarse - 3)...min(gh - minEvidenceRows, coarse + 3) {
                // 该偏移下的证据行：必须完整落在两帧内（o 越大重合越少）
                let overlapO = gh - o
                var rows: [Int] = []
                var y = 0
                while y < overlapO, rows.count < 24 {
                    if curInfo[y], anchorInfo[y + o], !sticky[y] {
                        rows.append(y)
                    }
                    y += 2
                }
                guard rows.count >= minEvidenceRows else { continue }
                // 每行成本（隔列采样）
                var rowCosts = [Int]()
                rowCosts.reserveCapacity(rows.count)
                for row in rows {
                    let aRow = (row + o) * gw
                    let cRow = row * gw
                    var sum = 0
                    var n = 0
                    var x = x0
                    while x < x1 {
                        let delta = Int(anchor.bytes[aRow + x]) - Int(cur.bytes[cRow + x])
                        sum += delta < 0 ? -delta : delta
                        x += 2
                        n += 1
                    }
                    rowCosts.append(n == 0 ? Int.max : sum / n)
                }
                // 丢最差 1/3 行后取均值
                rowCosts.sort()
                let keep = rowCosts.prefix(max(1, rowCosts.count * 2 / 3))
                let cost = keep.reduce(0, +) / keep.count
                if cost < bestCost {
                    bestCost = cost
                    bestOffset = o
                }
            }
            guard bestOffset != Int.max, bestCost <= costLimit else { return nil }
            bandOffsets.append(bestOffset)
            maxBandCost = max(maxBandCost, bestCost)
        }
        guard maxBandCost <= costLimit else { return nil }
        let spread = bandOffsets.max()! - bandOffsets.min()!
        guard spread <= bandAgreement else { return nil }
        // 偏移取三列中位
        let sorted = bandOffsets.sorted()
        return sorted[1]
    }

    // MARK: - 全分辨率精修

    /// 在 est ±4 全分辨率像素内用灰度 SAD 找最佳偏移（消除 0.5x 网格量化误差）
    static func refineFull(est: Int, anchor: CGImage, cur: CGImage) -> Int {
        let margin = 4
        let window = min(56, min(anchor.height, cur.height))
        let stripH = window - 2 * margin
        guard stripH >= 16, est >= margin,
              anchor.height >= est + stripH + margin else { return est }

        guard let anchorCrop = anchor.cropping(to: CGRect(x: 0, y: est - margin,
                                                          width: anchor.width, height: window)),
              let curCrop = cur.cropping(to: CGRect(x: 0, y: 0, width: cur.width, height: window)),
              let aG = GrayImage(cgImage: anchorCrop, scale: 1.0),
              let cG = GrayImage(cgImage: curCrop, scale: 1.0) else { return est }

        var bestCost = Int.max
        var bestK = margin
        for k in 0...(2 * margin) {
            var sum = 0
            for y in 0..<stripH {
                let aRow = (k + y) * aG.width
                let cRow = y * cG.width
                var x = 0
                while x < aG.width {
                    let delta = Int(aG.bytes[aRow + x]) - Int(cG.bytes[cRow + x])
                    sum += delta < 0 ? -delta : delta
                    x += 4
                }
            }
            if sum < bestCost {
                bestCost = sum
                bestK = k
            }
        }
        return est - margin + bestK
    }

    // MARK: - 缝合线选择

    /// 切割基准点 base = H-dFull。可向下多保留 k（2..seamSearch，偶数对齐 0.5x 网格）
    /// 行的内容（与已拼内容小幅重叠）。只有重叠带的「两帧渲染一致性成本」低于
    /// 中性阈值才移动切割点——亚像素滚动的渲染差异被藏进重叠区，
    /// 而不是在接缝处留下半行错位文字；一致性差则老老实实切在 base。
    static func selectSeam(anchorG: GrayImage, curG: GrayImage, dFull: Int, frameHeight: Int) -> Int {
        let base = frameHeight - dFull
        guard base > seamSearch, dFull > (seamSearch + 4) * 2 else { return base }

        let gw = curG.width
        let gh = curG.height
        let dHalf = Int((CGFloat(dFull) * matchScale).rounded())
        let baseHalf = gh - dHalf
        guard baseHalf > 2, dHalf > 6 else { return base }

        // k=0（零重叠）的隐性成本 = 宽松阈值；重叠带只有一致性优于它才被采纳
        var bestK = 0
        var bestCost = bandCostRelaxed
        var k = 2
        while k <= seamSearch {
            let cHalf = baseHalf - k / 2   // 0.5x 行：切割行
            guard cHalf >= 1 else { break }
            // 重叠带：cur[cHalf + j] 与 anchor[dHalf + cHalf + j] 显示同一内容位置
            var sum = 0
            var n = 0
            let rStart = dHalf + cHalf
            let rEnd = min(gh, rStart + 24)
            var r = rStart
            while r < rEnd {
                let aRow = r * gw
                let cRow = (r - dHalf) * gw
                var x = 0
                while x < gw {
                    let delta = Int(anchorG.bytes[aRow + x]) - Int(curG.bytes[cRow + x])
                    sum += delta < 0 ? -delta : delta
                    x += 4
                    n += 1
                }
                r += 1
            }
            let cost = n == 0 ? Int.max : sum / n
            if cost < bestCost {
                bestCost = cost
                bestK = k
            }
            k += 2
        }
        return base - bestK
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
                let delta = Int(a.bytes[ra + x]) - Int(b.bytes[rb + x])
                sum += delta < 0 ? -delta : delta
                x += colStride
                count += 1
            }
            y += rowStride
        }
        return count == 0 ? Int.max : sum / count
    }
}
