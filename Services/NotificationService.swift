import UserNotifications
import SwiftUI

// MARK: - Daily Verse + Habit Loop Notification Service
//
// 时区说明：所有触发器（08:00 每日经文 / 18:00 断签预警 / 19:00 里程碑激励 / 10:00 断签召回）
// 都基于 `Calendar.current`，即用户设备的本地时区。这意味着 18:00 触发即用户本地 18:00
// ——对欧美用户是下班路上，对亚洲用户是饭后，无需 A/B。设备时区变更时 iOS 会按新时区
// 自动重算下次触发时间。
// 如未来要按用户偏好时段（如"早 8 点"vs"晚 9 点"）做 A/B，扩展点：
// `scheduleHabitNotifications(_ preferredWindow: ReminderWindow?)` 注释位。

// MARK: - Reminder Window（每日经文推送时段）

/// 每日经文推送的时段。原先写死 8:00 —— 作息偏晚的人收到早上 8 点推送
/// 只会去关通知，而通知一关，整套习惯闭环（预警/召回/里程碑）全部失效。
/// 让用户自己挑时段，是保住通知权限最便宜的一步。
enum ReminderWindow: String, CaseIterable {
    case morning
    case evening

    var hour: Int { self == .morning ? 8 : 20 }
    var minute: Int { 0 }
    var labelKey: String { self == .morning ? "reminder_morning" : "reminder_evening" }
}

@MainActor
final class NotificationService: NSObject, ObservableObject {

    static let shared = NotificationService()

    private let apiBaseURL = "https://taomindapp.com"

    // 习惯闭环通知的稳定 identifier（取消/重排用）
    /// 通知点击后直达今日功课。
    /// 用户点开推送时最想做的事就是打卡，落到默认 tab 还得多点两下，
    /// 这两下就是 D1→D2 流失的一部分。
    static let practiceDeepLink = "taomind://practice"

    // 每日经文推送时段（Settings 可改，默认早晨）
    static let reminderWindowKey = "reminder.window"
    static var reminderWindow: ReminderWindow {
        ReminderWindow(rawValue: UserDefaults.standard.string(forKey: reminderWindowKey) ?? "") ?? .morning
    }

    private let missWarningId = "habit-miss-warning"
    private let churnRecallId = "habit-churn-recall"
    private let milestoneIncentiveId = "habit-milestone-incentive"
    private let eveningNudgeId = "habit-evening-nudge"

    // MARK: - Authorization

    /// Request notification permission (called once at launch)
    func requestPermission() {
        requestPermission { _ in }
    }

    func requestPermission(completion: @escaping @Sendable (Bool) -> Void) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            if granted {
                print("[Notifications] Permission granted ✅")
            } else if let error = error {
                print("[Notifications] Permission denied: \(error.localizedDescription)")
            } else {
                print("[Notifications] Permission denied by user")
            }
            DispatchQueue.main.async { completion(granted) }
        }
    }

    /// await 版本：引导末尾的提醒设置页需要等授权结果再继续。
    func requestPermissionAsync() async -> Bool {
        await withCheckedContinuation { continuation in
            requestPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    // MARK: - Schedule

    /// Fetch the daily verse and schedule tomorrow morning's notification
    func scheduleDailyVerse() async {
        // Cancel any existing pending notification first
        cancelScheduled()

        // Build notification content
        let content = UNMutableNotificationContent()
        // D1 延续（2026-12-18）：当天刚在引导里做完「今天的一件事」→ 明早推送
        // 接上同一件事，而不是换一条无关经文。次日启动后会自然回落到普通经文。
        if let oneThing = OnboardingContinuity.tomorrowNotificationBody() {
            content.title = AppState.tr("notif_d1_title")
            content.subtitle = AppState.tr("notif_d1_subtitle")
            content.body = oneThing
        } else {
            // build 50: 若已签到 + (Pro 或 trial) 且当日已有 cache → 用个性化 verse 推,
            // 否则走老 fixed verse(不阻塞 8am 推送)。
            let verse = await fetchTodaysVerseForNotification()
            content.title = AppState.tr("☯ Daily Wisdom")
            content.subtitle = "\(verse.source) · \(verse.localizedChapter)"
            content.body = verse.localizedVerse
        }
        content.sound = .default
        content.userInfo = ["deeplink": Self.practiceDeepLink]

        // 按用户选择的时段（默认早晨 8:00）重复推送
        let window = Self.reminderWindow
        var dateComponents = DateComponents()
        dateComponents.hour = window.hour
        dateComponents.minute = window.minute

        let trigger = UNCalendarNotificationTrigger(dateMatching: dateComponents, repeats: true)
        let request = UNNotificationRequest(
            identifier: "daily-verse",
            content: content,
            trigger: trigger
        )

        do {
            try await UNUserNotificationCenter.current().add(request)
            print("[Notifications] Daily verse scheduled for 8:00 AM ✅")
        } catch {
            print("[Notifications] Failed to schedule: \(error)")
        }
    }

    /// build 50: 8am 推送取 verse 优先用个性化 cache(避免 LLM 重跑)
    private func fetchTodaysVerseForNotification() async -> DailyVerse {
        let svc = PersonalizedDailyVerseService()
        // 用界面语言（含用户手动覆盖），不用系统语言 —— 英文系统手动切中文后
        // 二者不一致，读错语言槽就会推出英文经文。
        let language = AppState.currentLocaleId == "zh-Hans" ? "zh" : "en"
        if svc.isEligible(),
           let personalized = svc.cachedForToday(language: language) {
            return personalized
        }
        return await fetchTodayVerse()
    }

    /// Today's verse — API first, offline fallback. Shared by the morning push and the recall push.
    private func fetchTodayVerse() async -> DailyVerse {
        do {
            let client = APIClient(baseURL: apiBaseURL)
            return try await client.getDailyVerse()
        } catch {
            return VerseFallback.dailyVerse(isEnglish: AppState.currentLocaleId != "zh-Hans")
        }
    }

    /// Remove any scheduled daily verse notification
    func cancelScheduled() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["daily-verse"])
    }

    // MARK: - Habit loop (习惯闭环：断签预警 / 断签召回 / 里程碑激励)

    /// 依据最新打卡状态重排三类习惯通知。App 启动、打卡成功后、回到前台时调用。
    /// 全部为本地一次性通知（非推送），当天时段已过则当天不触发，属预期行为。
    func scheduleHabitNotifications() async {
        // 打卡状态在服务端，未登录无法判断，直接跳过
        guard AuthService.shared.isSignedIn else { return }
        cancelHabitNotifications()
        do {
            let status = try await CheckinService().fetchStatus()
            let dates = Set(status.checkins.map { $0.checkin_date })
            let cal = Calendar.current
            let today = dayString(Date())
            let yesterday = dayString(cal.date(byAdding: .day, value: -1, to: Date()) ?? Date())
            let streak = status.streak

            // 1) 断签预警：昨日已打卡、今日未打卡 → 18:00
            if dates.contains(yesterday) && !streak.todayDone {
                scheduleOneShot(
                    hour: 18, minute: 0, id: missWarningId,
                    title: AppState.tr("☯ Daily Wisdom"),
                    body: AppState.tr("miss_checkin_warning")
                )
            }

            // 2) 晚间兜底：今天还没打卡，且昨天的预警（18:00）不会触发
            //    （条件与 1) 互斥：昨天也没打的人拿不到 18:00，就在这里 21:00 补一次）。
            //    D1 流失是最容易救的一档，晚间是当天最后一个还能行动的时间窗。
            if !streak.todayDone && !dates.contains(yesterday) {
                scheduleOneShot(
                    hour: 21, minute: 0, id: eveningNudgeId,
                    title: AppState.tr("evening_nudge_title"),
                    body: String(
                        format: AppState.tr("evening_nudge_body_fmt"),
                        streak.currentStreak
                    )
                )
            }

            // 3) 断签召回：连续 ≥1 天未打卡 → 次日 10:00，推经文 + "连击还差一天恢复"。
            //    原先是 ≥2 天：昨天没打的人当天只有一条 18:00 预警，用户没响应就
            //    彻底安静到第三天 —— 而 D1 恰恰是最容易挽回的一档。
            if let last = streak.lastCheckinDate,
               let lastDate = Self.dayFormatter.date(from: last),
               let gap = cal.dateComponents([.day], from: lastDate, to: Date()).day,
               gap >= 1 {
                let verse = await fetchTodayVerse()
                scheduleOneShot(
                    hour: 10, minute: 0, id: churnRecallId,
                    title: AppState.tr("churn_recall_title"),
                    body: "\(verse.localizedVerse)\n\n\(AppState.tr("churn_recall_body"))"
                )
            }

            // 4) 里程碑激励：当前连续 N 天，明天恰好是里程碑（7/21/49/81）→ 19:00
            let milestones: Set<Int> = [7, 21, 49, 81]
            if !streak.todayDone && milestones.contains(streak.currentStreak + 1) {
                let target = streak.currentStreak + 1
                scheduleOneShot(
                    hour: 19, minute: 0, id: milestoneIncentiveId,
                    title: AppState.tr("milestone_incentive_title"),
                    body: AppState.tr("milestone_incentive_body_fmt", target)
                )
            }
        } catch {
            print("[Notifications] Habit scheduling failed: \(error)")
        }
    }

    /// Remove any scheduled habit-loop notification
    func cancelHabitNotifications() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers: [missWarningId, churnRecallId, milestoneIncentiveId, eveningNudgeId]
        )
    }

    // MARK: - Check status

    /// Whether a daily verse notification is already scheduled
    func isScheduled() async -> Bool {
        let pending = await UNUserNotificationCenter.current().pendingNotificationRequests()
        return pending.contains { $0.identifier == "daily-verse" }
    }

    // MARK: - Helpers

    /// 一次性日历通知：当天该时刻未到则触发；已过则不触发（不重复）。
    private func scheduleOneShot(hour: Int, minute: Int, id: String, title: String, body: String) {
        var comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        comps.hour = hour
        comps.minute = minute
        comps.second = 0

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["deeplink": Self.practiceDeepLink]

        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request) { error in
            if let error = error {
                print("[Notifications] \(id) schedule failed: \(error)")
            }
        }
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private func dayString(_ date: Date) -> String {
        Self.dayFormatter.string(from: date)
    }
}

// MARK: - Notification taps → 直达今日功课

extension Notification.Name {
    /// 点击习惯类通知后切到 Practice tab（ContentView tag = 3）
    static let openPracticeTab = Notification.Name("taomind.openPracticeTab")
}

extension NotificationService: UNUserNotificationCenterDelegate {
    /// App 在前台时也要把通知显示出来，否则习惯提醒在用户正开着 App 时静默丢失。
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        if let link = info["deeplink"] as? String, link == Self.practiceDeepLink {
            Task { @MainActor in
                NotificationCenter.default.post(name: .openPracticeTab, object: nil)
            }
        }
        completionHandler()
    }
}
