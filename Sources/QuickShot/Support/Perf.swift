import os

/// 轻量性能打点。Console.app 里按 subsystem "com.azure.quickshot" 过滤，
/// 可见各环节耗时（Interval 事件）。
enum Perf {
    static let signposter = OSSignposter(subsystem: "com.azure.quickshot", category: .pointsOfInterest)
}
