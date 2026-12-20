import SwiftUI
import UIKit

// MARK: - Onboarding（首启 6 屏：价值预告 → 生活困惑(症状语言) → 首次解读 → 今天的一件事 → 付费墙 → 提醒设置）
//
// 2026-12-18 改版（对齐 Starter Story 88 条 #24 / #51 / #75 / #86）：
//   ① 引导里就交付完整「每日闭环」：读一句 → 做一件今天能做的事 → 记下 → 解锁第一张纪念卡，
//      然后才看到付费墙。用户不再只是「看完介绍就走」。
//   ② 第 2 屏从抽象分类（商业决策 / 领导力…）换成症状语言（「躺下三小时，脑子还在开会」），
//      和网站 /library/problems 的文案同源，用户先认出自己。
//   ③ 付费墙关闭后不是直接结束：立刻请用户选提醒时段并开通知权限（承诺装置），
//      次早的推送内容接着「昨天那件事」（D1 延续）。
//   ④ 引导里的第一次「做了」不强制登录：先记本地，当天登录后自动补成真实打卡。
//
// 付费墙仍是第 5 屏（tag 4）；第 6 屏（tag 5）是付费墙关闭后才出现的提醒设置。
// 第 3 屏那次解读**不占用户每天 3 次免费额度**：APIClient 调用时不传 authToken。
// 2026-11-24 用户定：通知权限不再在首启前 3 屏要，挪到「体验 → 付费」热链路之后。

struct OnboardingView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var subscriptionManager: SubscriptionManager
    @Environment(\.dismiss) private var dismiss

    /// 老用户从设置里「重新查看新手引导」进入：只走一遍界面，不写任何首启状态/埋点/打卡。
    var isReplay: Bool = false

    @State private var page = 0
    @State private var selectedIntent: ScenarioType?

    // 第 3 屏：首次解读
    @State private var preview: WisdomResponse?
    @State private var isLoadingPreview = false
    @State private var previewFailed = false
    @State private var previewRequested = false

    // 第 4 屏：今天的一件事
    @State private var oneThingReflection = ""
    @State private var oneThingDone = false
    @State private var unlockedCard: CommemorativeCard?

    // 第 6 屏：提醒设置
    @State private var selectedReminderWindow: ReminderWindow = .morning
    @State private var isEnablingReminder = false
    @State private var showNotifDeniedAlert = false

    private let ink = DS.ink
    private let paper = DS.paper
    private let muted = DS.inkSoft

    var body: some View {
        ZStack {
            paper.ignoresSafeArea()

            VStack(spacing: 0) {
                TabView(selection: $page) {
                    valuePage.tag(0)
                    intentPage.tag(1)
                    previewPage.tag(2)
                    oneThingPage.tag(3)
                    paywallPage.tag(4)
                    reminderPage.tag(5)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .animation(.easeInOut(duration: 0.25), value: page)

                // 付费墙 / 提醒页各自整屏自带按钮，不叠引导的页码与底部按钮
                if page < 4 {
                    pageIndicator
                        .padding(.top, 8)
                        .padding(.bottom, 16)

                    actionButton
                        .padding(.horizontal, 28)
                        .padding(.bottom, 36)
                }
            }

            if isReplay {
                VStack {
                    HStack {
                        Spacer()
                        Button { dismiss() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(DS.ink)
                                .frame(width: 36, height: 36)
                                .background(Circle().fill(DS.paperHi))
                                .overlay(Circle().stroke(DS.bronze.opacity(0.25), lineWidth: 1))
                        }
                        .accessibilityLabel(AppState.tr("Close"))
                        .padding(.trailing, 20)
                        .padding(.top, 8)
                    }
                    Spacer()
                }
            }
        }
        .preferredColorScheme(.light)
        .onAppear {
            selectedReminderWindow = NotificationService.reminderWindow
            if !isReplay { Analytics.onboardingStep(0) }
        }
        .onChange(of: page) { newPage in
            if !isReplay { Analytics.onboardingStep(newPage) }
            // 进到第 3 屏才请求，避免首次启动就打一次没人看的 LLM
            if newPage == 2 { loadPreviewIfNeeded() }
        }
        .alert(AppState.tr("notif_denied_title"), isPresented: $showNotifDeniedAlert) {
            Button(AppState.tr("notif_denied_open_settings")) {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
                finish()
            }
            Button(AppState.tr("ob_reminder_not_now"), role: .cancel) { finish() }
        } message: {
            Text(AppState.tr("notif_denied_body"))
        }
    }

    // MARK: - Page 1: Value preview

    private var valuePage: some View {
        VStack(spacing: 28) {
            Spacer()

            ZStack {
                // 竖排装饰题字（品牌元素：道法自然）
                Text("道法自然")
                    .font(DS.display(64, weight: .black, relativeTo: .largeTitle))
                    .foregroundColor(DS.ink.opacity(0.07))
                    .lineSpacing(10)
                    .padding(.trailing, 18)
                VStack(spacing: 10) {
                    Text("TaoMind")
                        .font(DS.verse(40, relativeTo: .largeTitle))
                        .fontWeight(.semibold)
                        .foregroundColor(ink)
                    Text(AppState.tr("Ancient wisdom for today"))
                        .eyebrowStyle()
                }
            }

            VStack(alignment: .leading, spacing: 18) {
                valueRow(icon: "book", title: AppState.tr("A new verse every day"),
                         detail: AppState.tr("Tao Te Ching and Diamond Sutra, one chapter at a time"))
                valueRow(icon: "sparkles", title: AppState.tr("Ask the sage about anything"),
                         detail: AppState.tr("Get guidance rooted in 2,500-year-old wisdom"))
                valueRow(icon: "flame", title: AppState.tr("Build a practice that sticks"),
                         detail: AppState.tr("Daily check-ins, streaks and gentle reminders"))
            }
            .padding(.horizontal, 32)

            // 社交证明：放在价值点之后，制造"很多人已经在用"暗示
            Text(AppState.tr("onboarding_social_proof"))
                .font(.subheadline)
                .foregroundColor(DS.bronze)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Spacer()
        }
        .padding(.top, 48)
    }

    // MARK: - Page 2: Personalization hook（症状语言，对齐网站 problems 页）

    private var intentPage: some View {
        VStack(spacing: 24) {
            Spacer()

            Text(AppState.tr("What do you most want to solve right now?"))
                .font(.custom("Georgia", size: 26, relativeTo: .title2))
                .fontWeight(.semibold)
                .foregroundColor(ink)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            Text(AppState.tr("ob_intent_sub"))
                .font(.subheadline)
                .foregroundColor(muted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            VStack(spacing: 12) {
                ForEach(ScenarioType.allCases) { scenario in
                    intentRow(scenario)
                }
            }
            .padding(.horizontal, 28)

            Spacer()
        }
        .padding(.top, 40)
    }

    // MARK: - Page 3: First real reading

    private var previewPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                // 眉标 + 标题
                VStack(alignment: .leading, spacing: 8) {
                    Text(AppState.tr("ob_preview_eyebrow"))
                        .eyebrowStyle()
                    Text(AppState.tr("ob_preview_title"))
                        .font(DS.display(27, weight: .bold, relativeTo: .title2))
                        .foregroundColor(ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(AppState.tr("ob_preview_sub"))
                        .font(.subheadline)
                        .foregroundColor(muted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // 用户选的困惑（症状原话，证明这是为他算的）
                if let intent = selectedIntent {
                    HStack(spacing: 10) {
                        Image(systemName: intent.icon)
                            .font(.subheadline)
                            .foregroundColor(DS.bronzeDeep)
                        Text(Self.symptomLabel(for: intent))
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundColor(ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: DS.Radius.small)
                            .fill(DS.bronze.opacity(0.08))
                    )
                }

                if let preview = preview {
                    readingCard(preview)
                } else if isLoadingPreview {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(AppState.tr("ob_preview_loading"))
                            .font(.footnote)
                            .foregroundColor(muted)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                } else if previewFailed {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(AppState.tr("ob_preview_failed"))
                            .font(.subheadline)
                            .foregroundColor(muted)
                        Button(AppState.tr("Retry")) {
                            previewRequested = false
                            loadPreviewIfNeeded()
                        }
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundColor(DS.cinnabar)
                    }
                    .padding(.vertical, 24)
                }

                // 锁住的后半段：让用户知道完整解读还有什么（「今天的一件事」下一步就送）
                VStack(spacing: 10) {
                    lockedRow(icon: "text.magnifyingglass",
                              text: AppState.tr("ob_preview_locked_reflection"))
                    lockedRow(icon: "bubble.left.and.text.bubble.right",
                              text: AppState.tr("ob_preview_locked_followup"))
                }

                Text(AppState.tr("ob_preview_free_note"))
                    .font(.caption)
                    .foregroundColor(muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
            .padding(.horizontal, 28)
            .padding(.top, 40)
            .padding(.bottom, 24)
        }
    }

    /// 解读卡：只展示原文 + 一句「老子怎么说」，其余折叠在锁后面。
    private func readingCard(_ response: WisdomResponse) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(AppState.tr("The Passage").uppercased())
                .font(DS.eyebrowFont)
                .tracking(DS.eyebrowTracking)
                .foregroundColor(DS.bronzeDeep)

            Text(response.passage)
                .font(DS.verse(19, relativeTo: .body))
                .foregroundColor(ink)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)

            Divider().overlay(DS.bronze.opacity(0.25))

            Text(AppState.tr("The Wisdom").uppercased())
                .font(DS.eyebrowFont)
                .tracking(DS.eyebrowTracking)
                .foregroundColor(DS.bronzeDeep)

            Text(response.wisdom)
                .font(.body)
                .foregroundColor(DS.inkSoft)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.card)
                .fill(DS.paperHi)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.card)
                .stroke(DS.bronze.opacity(0.18), lineWidth: 1)
        )
    }

    private func lockedRow(icon: String, text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.footnote)
                .foregroundColor(DS.inkFaint)
                .frame(width: 20)
            Text(text)
                .font(.footnote)
                .foregroundColor(DS.inkSoft)
            Spacer()
            Image(systemName: "lock.fill")
                .font(.caption2)
                .foregroundColor(DS.inkFaint)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.small)
                .fill(DS.ink.opacity(0.03))
        )
    }

    // MARK: - Page 4: 今天的一件事（第一个真实动作 + 第一张纪念卡）

    private var oneThingPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(AppState.tr("ob_onething_eyebrow"))
                        .eyebrowStyle()
                    Text(AppState.tr("ob_onething_title"))
                        .font(DS.display(27, weight: .bold, relativeTo: .title2))
                        .foregroundColor(ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(AppState.tr("ob_onething_sub"))
                        .font(.subheadline)
                        .foregroundColor(muted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // 从刚才那一卦落下来的「今天的一件事」
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "checkmark.seal")
                        .font(.title3)
                        .foregroundColor(DS.cinnabar)
                    Text(oneThingText)
                        .font(DS.verse(19, relativeTo: .body))
                        .foregroundColor(ink)
                        .lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: DS.Radius.card)
                        .fill(DS.paperHi)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Radius.card)
                        .stroke(DS.bronze.opacity(0.18), lineWidth: 1)
                )

                if oneThingDone {
                    VStack(spacing: 14) {
                        if let card = unlockedCard {
                            Text(AppState.tr("card_unlock_title"))
                                .font(.footnote)
                                .foregroundColor(DS.bronzeDeep)
                            CardFaceView(card: card, isChinese: appState.language == .chinese)
                                .frame(width: 150)
                        }
                        Text(AppState.tr("ob_onething_done_note"))
                            .font(.footnote)
                            .foregroundColor(muted)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)
                } else {
                    TextField(AppState.tr("ob_onething_reflect_placeholder"),
                              text: $oneThingReflection, axis: .vertical)
                        .lineLimit(2...4)
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: DS.Radius.small)
                                .fill(DS.paperHi)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: DS.Radius.small)
                                .stroke(DS.bronze.opacity(0.25), lineWidth: 1)
                        )
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 40)
            .padding(.bottom, 24)
        }
    }

    private var oneThingText: String {
        let fromAPI = (preview?.way_forward ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !fromAPI.isEmpty { return fromAPI }
        let scenario = selectedIntent ?? .business_decision
        return Self.fallbackWay(for: scenario, isEnglish: appState.language == .english)
    }

    private func performOneThingDone() {
        let scenario = selectedIntent ?? .business_decision
        let passage = preview?.passage ?? ""
        let way = oneThingText
        let typed = oneThingReflection.trimmingCharacters(in: .whitespacesAndNewlines)
        let reflection = typed.isEmpty
            ? String(format: AppState.tr("ob_onething_default_reflection"), way)
            : typed

        // 老用户回看：只演示纪念卡，不写引导状态、不补打卡、不标记埋点
        if isReplay {
            unlockedCard = CommemorativeCardSeries.card(1)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            withAnimation { oneThingDone = true }
            return
        }

        OnboardingContinuity.markOneThingDone(
            passage: passage,
            oneThing: way,
            reflection: reflection,
            intent: scenario.apiValue
        )
        unlockedCard = CommemorativeCardSeries.grantRandomUnownedCard(targetCount: 1)
        if let card = unlockedCard {
            Analytics.cardUnlocked(number: card.number)
        }
        Analytics.onboardingOneThingDone(intent: scenario.apiValue)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation { oneThingDone = true }
        // 已登录（老用户重装）→ 立即同步成真实打卡；未登录则等登录后补
        Task { await OnboardingContinuity.syncPendingCheckin() }
    }

    // MARK: - Page 5: Paywall

    private var paywallPage: some View {
        PaywallView(
            context: .onboarding,
            onClose: {
                // isPro 翻 true 也走这里（购买成功）→ 已付费就直接收尾；
                // 手动关闭 → 先去第 6 屏把「明天的提醒」设好。
                if subscriptionManager.isPro {
                    finish()
                } else {
                    withAnimation { page = 5 }
                }
            },
            onStartTrial: { finish() }
        )
    }

    // MARK: - Page 6: 提醒设置（付费墙关闭后的承诺装置）

    private var reminderPage: some View {
        VStack(alignment: .leading, spacing: 22) {
            Spacer(minLength: 12)

            VStack(alignment: .leading, spacing: 8) {
                Text(AppState.tr("ob_reminder_eyebrow"))
                    .eyebrowStyle()
                Text(AppState.tr("ob_reminder_title"))
                    .font(DS.display(27, weight: .bold, relativeTo: .title2))
                    .foregroundColor(ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(AppState.tr("ob_reminder_sub"))
                    .font(.subheadline)
                    .foregroundColor(muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 12) {
                ForEach(ReminderWindow.allCases, id: \.self) { window in
                    reminderRow(window)
                }
            }

            Spacer(minLength: 12)

            primaryButton(title: AppState.tr("ob_reminder_enable"),
                          enabled: !isEnablingReminder) {
                enableReminder()
            }

            Button {
                Analytics.track("reminder_set", ["window": "skipped"])
                finish()
            } label: {
                Text(AppState.tr("ob_reminder_not_now"))
                    .font(.footnote)
                    .foregroundColor(muted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isEnablingReminder)
        }
        .padding(.horizontal, 28)
        .padding(.top, 44)
        .padding(.bottom, 30)
    }

    private func reminderRow(_ window: ReminderWindow) -> some View {
        let isSelected = selectedReminderWindow == window
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.easeInOut(duration: 0.15)) { selectedReminderWindow = window }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: window == .morning ? "sunrise" : "moon.stars")
                    .font(.title3)
                    .foregroundColor(isSelected ? DS.paperHi : DS.bronze)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text(AppState.tr(window.labelKey))
                        .font(.body)
                        .fontWeight(isSelected ? .semibold : .regular)
                        .foregroundColor(isSelected ? DS.paperHi : ink)
                    Text(AppState.tr(window == .morning ? "ob_reminder_morning_detail" : "ob_reminder_evening_detail"))
                        .font(.footnote)
                        .foregroundColor(isSelected ? DS.paperHi.opacity(0.75) : muted)
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(DS.paperHi)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.small)
                    .fill(isSelected ? DS.ink : DS.paperHi)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.small)
                    .stroke(isSelected ? Color.clear : DS.bronze.opacity(0.25), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func enableReminder() {
        if isReplay {
            dismiss()
            return
        }
        guard !isEnablingReminder else { return }
        isEnablingReminder = true
        let window = selectedReminderWindow
        UserDefaults.standard.set(window.rawValue, forKey: NotificationService.reminderWindowKey)
        Task {
            let granted = await NotificationService.shared.requestPermissionAsync()
            Analytics.track("reminder_set", [
                "window": window.rawValue,
                "granted": granted ? "1" : "0"
            ])
            guard granted else {
                await MainActor.run {
                    isEnablingReminder = false
                    showNotifDeniedAlert = true
                }
                return
            }
            await NotificationService.shared.scheduleDailyVerse()
            await MainActor.run {
                isEnablingReminder = false
                finish()
            }
        }
    }

    // MARK: - Preview loading

    private func loadPreviewIfNeeded() {
        guard !previewRequested else { return }
        previewRequested = true
        isLoadingPreview = true
        previewFailed = false

        let scenario = selectedIntent ?? .business_decision
        let question = Self.previewQuestion(for: scenario)
        let language = appState.language.rawValue

        Task {
            do {
                // ⚠️ 刻意不传 authToken：这次解读走匿名限额，不消耗用户每天 3 次额度
                let response = try await APIClient().seekWisdom(
                    question: question,
                    scenarioType: scenario.apiValue,
                    temperature: 0.4,
                    language: language,
                    authToken: nil
                )
                await MainActor.run {
                    preview = response
                    isLoadingPreview = false
                    if !isReplay { Analytics.onboardingPreview(ok: true, intent: scenario.apiValue) }
                }
            } catch {
                await MainActor.run {
                    // 匿名通道撞 IP 限额 / 断网 → 用本地样本，别让引导页卡在转圈
                    preview = Self.fallbackReading(for: scenario, isEnglish: language == "en")
                    previewFailed = preview == nil
                    isLoadingPreview = false
                    if !isReplay { Analytics.onboardingPreview(ok: false, intent: scenario.apiValue) }
                }
            }
        }
    }

    // MARK: - Labels / fallbacks

    /// 症状语言标签（对齐网站 /library/problems 的写法）。
    private static func symptomLabel(for scenario: ScenarioType) -> String {
        AppState.tr("ob_intent_\(scenario.apiValue)")
    }

    private static func categoryLabel(for scenario: ScenarioType) -> String {
        AppState.tr("ob_intent_cat_\(scenario.apiValue)")
    }

    /// 症状口吻的第一人称提问（喂给 LLM 的 preview question）。
    private static func previewQuestion(for scenario: ScenarioType) -> String {
        switch scenario {
        case .business_decision:
            return "Every option looks right and none of them do. I keep going back and forth on one decision and I can't commit."
        case .leadership:
            return "My team isn't moving. The harder I push, the more they drift, and I can't tell whether to push harder or step back."
        case .career:
            return "Every morning the first thought is wanting to call in sick. I want to change something, but I'm afraid of losing what I already have."
        case .personal:
            return "I lie in bed for three hours and my mind is still in a meeting. Something has been weighing on me for weeks."
        case .conflict:
            return "I've explained it three times and they still don't believe me. Neither of us will move."
        }
    }

    private static func fallbackWay(for scenario: ScenarioType, isEnglish: Bool) -> String {
        switch scenario {
        case .business_decision:
            return isEnglish
                ? "Today, write down one clear stopping condition for this decision — a date or an amount — and let it decide for you."
                : "今天只做一件事：给这个决定写下一个明确的「到此为止」的条件（一个日期或一个数目），然后按它办。"
        case .leadership:
            return isEnglish
                ? "Find one person on your team today. Tell them nothing — just ask: where are you stuck?"
                : "今天找团队里一个人，先不给建议，只问一句：「你现在卡在哪？」"
        case .career:
            return isEnglish
                ? "Before you stop working today, spend ten minutes updating your resume or sending one application you're curious about."
                : "今天下班前，花十分钟更新简历，或投递一个你有点心动的岗位。"
        case .personal:
            return isEnglish
                ? "Tonight before sleep, write the thing that's weighing on you down in one sentence. Close the notebook. Deal with it tomorrow."
                : "今晚睡前，把压着你的那件事写下来一句话。写完合上，明天再说。"
        case .conflict:
            return isEnglish
                ? "Today, don't explain your side again. Ask them one question: what matters most to you in this?"
                : "今天先不再解释自己，只问对方一句：「这件事里，你最在意的是什么？」"
        }
    }

    /// 本地兜底样本（匿名通道失败时用）。每条约 2 句，够撑住第 3 屏的形制。
    private static func fallbackReading(for scenario: ScenarioType, isEnglish: Bool) -> WisdomResponse? {
        let pair: (zh: String, en: String, wisdomZh: String, wisdomEn: String)
        switch scenario {
        case .business_decision:
            pair = ("知足不辱，知止不殆，可以长久。",
                    "Knowing when enough is enough keeps you from disgrace; knowing when to stop keeps you from danger. This is how you last.",
                    "你迟迟定不下来，多半是因为没给自己一个「到此为止」的条件。先定停手线，再定选项。",
                    "You are stuck because you never set a stopping condition. Decide when to stop first, then choose.")
        case .leadership:
            pair = ("太上，下知有之；其次，亲而誉之；其次，畏之；其次，侮之。",
                    "The best leader is barely noticed. The next is loved and praised. The next is feared. The worst is mocked.",
                    "团队散了，先别加大力度。最好的带领是让人几乎感觉不到你在推。",
                    "When the team drifts, do not push harder. The best leading is the kind people barely notice.")
        case .career:
            pair = ("千里之行，始于足下。",
                    "A journey of a thousand miles begins beneath your feet.",
                    "你想动，又怕失去现有的。先做一件本周就能完成的小动作，而不是先辞职。",
                    "You want to move but fear losing what you have. Do one small thing this week, not a resignation.")
        case .personal:
            pair = ("上善若水。水善利万物而不争。",
                    "The highest good is like water: it benefits all things without competing.",
                    "这件事越用力越僵。先退半步，让它自己露出形状。",
                    "The harder you grip this, the stiffer it gets. Step back half a pace and let it show its shape.")
        case .conflict:
            pair = ("夫唯不争，故天下莫能与之争。",
                    "It is because he does not contend that no one in the world can contend with him.",
                    "你不需要赢这一场。先停止证明自己是对的，僵局才有缝。",
                    "You do not need to win this one. Stop proving you are right, and the deadlock opens.")
        }
        return WisdomResponse(
            passage: isEnglish ? pair.en : pair.zh,
            wisdom: isEnglish ? pair.wisdomEn : pair.wisdomZh,
            reflection: "",
            way_forward: fallbackWay(for: scenario, isEnglish: isEnglish)
        )
    }

    // MARK: - Bottom controls

    private var pageIndicator: some View {
        HStack(spacing: 8) {
            ForEach(0..<4, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i == page ? DS.cinnabar : DS.ink.opacity(0.15))
                    .frame(width: i == page ? 18 : 6, height: 4)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: page)
    }

    @ViewBuilder
    private var actionButton: some View {
        if page == 0 {
            primaryButton(title: AppState.tr("Continue")) { withAnimation { page = 1 } }
        } else if page == 1 {
            primaryButton(title: AppState.tr("Continue"),
                          enabled: selectedIntent != nil) {
                // 记录生活困惑方向（随当日打卡传给后端，影响第一天名师指点）
                if let intent = selectedIntent {
                    appState.userIntent = intent.apiValue
                }
                withAnimation { page = 2 }
            }
        } else if page == 2 {
            primaryButton(title: AppState.tr("ob_preview_cta"),
                          enabled: preview != nil && !isLoadingPreview) {
                withAnimation { page = 3 }
            }
        } else {
            // page == 3：今天的一件事
            if oneThingDone {
                primaryButton(title: AppState.tr("Continue")) {
                    withAnimation { page = 4 }
                }
            } else {
                primaryButton(title: AppState.tr("ob_onething_do")) {
                    performOneThingDone()
                }
            }
        }
    }

    private func primaryButton(title: String, enabled: Bool = true,
                               action: @escaping () -> Void) -> some View {
        Button(action: {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        }) {
            Text(title)
                .font(.headline)
                .tracking(3)
                .foregroundColor(enabled ? DS.paperHi : DS.inkFaint)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(
                    RoundedRectangle(cornerRadius: DS.Radius.button)
                        .fill(enabled ? DS.cinnabar : DS.ink.opacity(0.12))
                )
        }
        .disabled(!enabled)
    }

    // MARK: - Row helpers

    private func valueRow(icon: String, title: String, detail: String) -> some View {
        HStack(spacing: 16) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundColor(ink)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .fontWeight(.semibold)
                    .foregroundColor(ink)
                Text(detail)
                    .font(.footnote)
                    .foregroundColor(muted)
            }
        }
    }

    private func intentRow(_ scenario: ScenarioType) -> some View {
        let isSelected = selectedIntent == scenario
        return Button {
            withAnimation(.easeInOut(duration: 0.15)) { selectedIntent = scenario }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: scenario.icon)
                    .font(.title3)
                    .foregroundColor(isSelected ? DS.paperHi : DS.bronze)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 3) {
                    // 症状原话为主标题 — 用户先认出「这就是我」
                    Text(Self.symptomLabel(for: scenario))
                        .font(.body)
                        .fontWeight(isSelected ? .semibold : .regular)
                        .foregroundColor(isSelected ? DS.paperHi : ink)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(Self.categoryLabel(for: scenario))
                        .font(.caption)
                        .foregroundColor(isSelected ? DS.paperHi.opacity(0.65) : muted)
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(DS.paperHi)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.small)
                    .fill(isSelected ? DS.ink : DS.paperHi)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.small)
                    .stroke(isSelected ? Color.clear : DS.bronze.opacity(0.25), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func finish() {
        if isReplay {
            dismiss()
            return
        }
        Analytics.onboardingComplete(intent: appState.userIntent ?? "")
        OnboardingContinuity.markCompleted()
        appState.hasSeenOnboarding = true
        // 新用户第一屏落在 Practice（今日经文 + 打卡），而不是 AI 求问页：
        // 习惯养成从「今天读一句、记一笔」起步，先读经文再看别的。
        appState.selectedTab = 3
        // 把刚选好的提醒时段 / D1 延续内容写进已排程的每日推送
        Task { await NotificationService.shared.scheduleDailyVerse() }
        dismiss()
    }
}
