import Foundation

/// 轻量自建漏斗埋点：fire-and-forget 打到自家后端 /analytics/track。
/// 只上报事件名与非内容属性（弹墙场景、套餐 id、卡编号）——绝不上报用户输入内容。
/// 后端未部署/离线时静默失败，不影响任何功能路径。
@MainActor
enum Analytics {
    static func track(_ event: String, _ properties: [String: String] = [:]) {
        Task {
            try? await APIClient().trackEvent(event: event, properties: properties)
        }
    }

    // 语义化便捷入口（事件名必须与后端 TRACKABLE_EVENTS 白名单一致）
    static func paywallView(context: PaywallContext) {
        track("paywall_view", ["context": String(describing: context)])
    }
    static func purchaseStart(packageID: String) { track("purchase_start", ["package": packageID]) }
    static func purchaseSuccess(packageID: String) { track("purchase_success", ["package": packageID]) }
    static func purchaseFail(packageID: String) { track("purchase_fail", ["package": packageID]) }
    static func cardUnlocked(number: Int) { track("card_unlocked", ["number": "\(number)"]) }
    /// 打卡完成：带当前连击数，用来算 D1/D3 留存曲线。
    static func checkinCompleted(streak: Int) { track("checkin_completed", ["streak": "\(streak)"]) }
    static func collectionOpened() { track("collection_opened") }

    // MARK: - 首启漏斗（2026-12-18 加：分层转化率逐级可见）

    static func onboardingStep(_ step: Int) { track("ob_step", ["step": "\(step)"]) }
    static func onboardingPreview(ok: Bool, intent: String) {
        track(ok ? "ob_preview_ok" : "ob_preview_fail", ["intent": intent])
    }
    static func onboardingOneThingDone(intent: String) { track("ob_one_thing_done", ["intent": intent]) }
    static func onboardingComplete(intent: String) { track("ob_complete", ["intent": intent]) }
    static func paywallDismiss(context: PaywallContext) {
        track("paywall_dismiss", ["context": String(describing: context)])
    }
    /// 用户第一次真正完成打卡（含引导里补同步的那一次）。
    static func firstCheckin(intent: String) { track("first_checkin", ["intent": intent]) }
}
