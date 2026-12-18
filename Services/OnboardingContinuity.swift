import Foundation

// MARK: - 首启引导的「第一天功课」延续状态（本地）
//
// 引导第 3 屏的「今天的一件事」不强制登录：点「我做到了」先记在本地，
// 之后用户登录/注册时（当天内）再补成一条真实的打卡记录。
// 同时，D1 早上的经文推送会接上昨天那件事，而不是换一条无关的经文。
//
// 全部状态都在 UserDefaults，不涉及服务端 schema。

enum OnboardingContinuity {
    private static let d = UserDefaults.standard

    private static let firstActionDateKey = "onboarding.firstActionDate"
    private static let oneThingKey = "onboarding.oneThing"
    private static let passageKey = "onboarding.passage"
    private static let reflectionKey = "onboarding.reflection"
    private static let intentKey = "onboarding.pendingIntent"
    private static let syncedDateKey = "onboarding.pendingSyncedDate"
    private static let completedDateKey = "onboarding.completedDate"
    private static let lastReturnTrackedKey = "onboarding.lastReturnTracked"
    private static let firstCheckinTrackedKey = "analytics.firstCheckinTracked"

    static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private static func dayString(_ date: Date = Date()) -> String {
        dayFormatter.string(from: date)
    }

    // MARK: - Record

    /// 引导第 3 屏点「我做到了」时写入。
    static func markOneThingDone(passage: String, oneThing: String, reflection: String, intent: String) {
        let today = dayString()
        d.set(today, forKey: firstActionDateKey)
        d.set(oneThing, forKey: oneThingKey)
        d.set(passage, forKey: passageKey)
        d.set(reflection, forKey: reflectionKey)
        d.set(intent, forKey: intentKey)
        // 新的一天 → 允许再次同步
        if d.string(forKey: syncedDateKey) != today {
            d.removeObject(forKey: syncedDateKey)
        }
    }

    /// 引导全部结束（离开付费墙 / 提醒页）时写入。
    static func markCompleted() {
        d.set(dayString(), forKey: completedDateKey)
    }

    static var hasDoneOneThingToday: Bool {
        d.string(forKey: firstActionDateKey) == dayString()
    }

    // MARK: - D1 continuation

    /// 当天完成过「一件事」→ 明天早上的推送改为接上这件事（而不是随机经文）。
    static func tomorrowNotificationBody() -> String? {
        guard d.string(forKey: firstActionDateKey) == dayString() else { return nil }
        let line = (d.string(forKey: oneThingKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return nil }
        return line.count > 120 ? String(line.prefix(118)) + "…" : line
    }

    /// 昨天完成过「一件事」→ 今天首页（Practice）顶部继续展示同一件事。
    static var yesterdayOneThing: String? {
        guard let s = d.string(forKey: firstActionDateKey),
              let date = dayFormatter.date(from: s),
              Calendar.current.isDateInYesterday(date) else { return nil }
        let line = (d.string(forKey: oneThingKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return line.isEmpty ? nil : line
    }

    /// 走过引导的次日冷启动 → 直接落在 Practice（延续昨天那件事），而不是求问页。
    static var shouldOpenPracticeOnLaunch: Bool {
        if yesterdayOneThing != nil { return true }
        guard let s = d.string(forKey: completedDateKey),
              let date = dayFormatter.date(from: s) else { return false }
        return Calendar.current.isDateInYesterday(date)
    }

    /// 引导结束日距今第几天（0 = 当天）。没走过新引导返回 nil。
    static func daysSinceCompletion() -> Int? {
        guard let s = d.string(forKey: completedDateKey),
              let date = dayFormatter.date(from: s) else { return nil }
        let cal = Calendar.current
        return cal.dateComponents([.day],
                                  from: cal.startOfDay(for: date),
                                  to: cal.startOfDay(for: Date())).day
    }

    /// App 启动时调用：走过引导后第 1 / 3 / 7 天回来 → 记一条留存埋点（每天只记一次）。
    @MainActor
    static func trackReturnIfNeeded() {
        guard let days = daysSinceCompletion() else { return }
        let event: String
        switch days {
        case 1: event = "d1_open"
        case 3: event = "d3_open"
        case 7: event = "d7_open"
        default: return
        }
        let stamp = "\(event)@\(dayString())"
        guard d.string(forKey: lastReturnTrackedKey) != stamp else { return }
        d.set(stamp, forKey: lastReturnTrackedKey)
        Analytics.track(event, ["days": "\(days)"])
    }

    // MARK: - Pending check-in → real check-in

    struct Pending {
        let passage: String
        let reflection: String
        let intent: String
    }

    /// 待同步的引导打卡（仅当天有效，避免多日后登录把旧经文记成今天）。
    static func pendingCheckinForToday() -> Pending? {
        let today = dayString()
        guard d.string(forKey: firstActionDateKey) == today,
              d.string(forKey: syncedDateKey) != today,
              let passage = d.string(forKey: passageKey), !passage.isEmpty else { return nil }
        return Pending(
            passage: passage,
            reflection: d.string(forKey: reflectionKey) ?? "",
            intent: d.string(forKey: intentKey) ?? ""
        )
    }

    private static func markPendingSynced() {
        d.set(dayString(), forKey: syncedDateKey)
    }

    /// 已登录时调用：把引导里做过的第一步补成一条真实打卡。
    /// 服务端要求 reflection 非空；引导页保证写入时已兜底默认感悟。
    @MainActor
    static func syncPendingCheckin() async {
        guard AuthService.shared.isSignedIn,
              let pending = pendingCheckinForToday() else { return }
        do {
            let result = try await CheckinService().saveCheckin(
                source: "verse",
                verseText: pending.passage,
                reflection: pending.reflection,
                intent: pending.intent.isEmpty ? nil : pending.intent
            )
            markPendingSynced()
            if !d.bool(forKey: firstCheckinTrackedKey) {
                d.set(true, forKey: firstCheckinTrackedKey)
                Analytics.firstCheckin(intent: pending.intent)
            }
            Analytics.checkinCompleted(streak: result.streak.currentStreak)
        } catch {
            print("[Onboarding] pending check-in sync failed: \(error)")
        }
    }

    /// 首次打卡完成时调用（PracticeView 正常打卡路径），保证 first_checkin 只报一次。
    @MainActor
    static func markFirstCheckinIfNeeded(intent: String) {
        guard !d.bool(forKey: firstCheckinTrackedKey) else { return }
        d.set(true, forKey: firstCheckinTrackedKey)
        Analytics.firstCheckin(intent: intent)
    }
}
