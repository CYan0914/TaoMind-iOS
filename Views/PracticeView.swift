import SwiftUI
import AuthenticationServices
import WidgetKit

// MARK: - Daily Practice (每日功课)

struct PracticeView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var subscriptionManager: SubscriptionManager
    @EnvironmentObject var authService: AuthService

    @State private var source: String = "verse"        // "verse" | "wisdom"
    @State private var reflection: String = ""
    @State private var status: CheckinListResponse?
    @State private var feedback: String?
    @State private var isLoading = false
    @State private var isSaving = false
    @State private var isAskingMaster = false
    @State private var isEditingToday = false
    @State private var errorMessage: String?
    @State private var chatMessages: [ChatMessage] = []
    @State private var chatInput: String = ""
    @State private var isSendingChat = false
    @State private var showBackfill = false
    @State private var milestone: MilestoneInfo?
    @State private var shareCardContent: ShareCardContent?
    @State private var showMonthlyReport = false
    @State private var newCard: CommemorativeCard?
    @State private var showCardCollection = false
    // Library 另有底 tab（2026-09-10 恢复）；这里是 Practice 内的场景入口（双通道）。
    @State private var showLibrary = false
    /// 7 天体验卡刚发放时的到期时间（非 nil 即弹告知）
    @State private var trialGrantedUntil: Date?
    /// 写感悟的语音输入（与求取智慧页共用 SpeechService）
    @StateObject private var speechService = SpeechService()
    @State private var showSpeechPermissionDenied = false
    /// 主屏小组件引导（只在打卡完成后出现一次）
    @AppStorage("widget.guide.dismissed") private var widgetGuideDismissed = false
    /// 首次打卡完成后要一次通知权限（2026-11-24 起从首启挪到这里）。
    /// 首启就要权限通过率极低，还会打断「体验→付费」的热链路；
    /// 刚打完卡是用户最愿意接收「明天见」的时刻。
    @AppStorage("notifications.promptedAfterCheckin") private var promptedNotificationsAfterCheckin = false
    @State private var widgetInstalled = false

    /// 连续打卡换体验卡的门槛，与后端 TRIAL_STREAK_THRESHOLD 对齐
    private static let trialStreakGoal = 7

    private let service = CheckinService()

    var body: some View {
        Group {
            if authService.isSignedIn {
                practiceContent
            } else {
                signedOutContent
            }
        }
        .navigationTitle("Practice")
        .paperBackground()
        .task {
            checkWidgetInstalled()
            if authService.isSignedIn {
                await OnboardingContinuity.syncPendingCheckin()
                await loadStatus()
            }
        }
        .onChange(of: authService.isSignedIn) { signedIn in
            if signedIn {
                Task {
                    // 引导里做过的「今天的一件事」→ 登录后补成真实打卡，再刷新连击
                    await OnboardingContinuity.syncPendingCheckin()
                    await loadStatus()
                }
            }
        }
        // 首次打卡完成 → 要一次通知权限（只一次，拒绝后不再骚扰）
        .onChange(of: status?.streak.todayDone) { done in
            guard done == true, !promptedNotificationsAfterCheckin else { return }
            promptedNotificationsAfterCheckin = true
            NotificationService.shared.requestPermission { granted in
                // 拿到权限立刻按当前时段排程一次，别等下次冷启动
                if granted {
                    Task { await NotificationService.shared.scheduleDailyVerse() }
                }
            }
        }
        // build 50: 登录后 / 升级 Pro / 切换心情 → 重评估个性化 verse
        .onChange(of: subscriptionManager.isPro) { _ in
            Task { await loadPersonalizedVerseIfEligible() }
        }
        .onChange(of: appState.todaysMood) { _ in
            Task { await loadPersonalizedVerseIfEligible() }
        }
        // 切语言不再单独订阅:1.8.0 这里和 TaoMindApp 各挂了一条 onChange,
        // 同一次切语言派发两个并发 Task 各跑完整网络流程,谁后写谁赢 ——
        // 英文模式下发起、用户已切回中文后才返回的结果会把一份「中文槽为空」
        // 的英文产物写进 appState.dailyVerse,中文界面读到空白。语言变化只由
        // TaoMindApp 一处处理;进 Practice 时 loadStatus() 末尾仍会补一次。
        .sheet(isPresented: $showBackfill) {
            if let date = status?.backfill?.targetDate {
                BackfillView(targetDate: date) {
                    Task {
                        await loadStatus()
                        presentNewCardIfUnlocked()
                    }
                }
            }
        }
        .sheet(item: $milestone) { m in
            MilestoneCelebrationView(milestone: m, isChinese: appState.language == .chinese) {
                shareMilestone(m)
            }
            .presentationDetents([.medium])
        }
        .sheet(item: $shareCardContent) { content in
            ShareCardPreviewSheet(content: content)
        }
        .sheet(item: $newCard) { card in
            CommemorativeCardUnlockView(card: card, totalCheckins: status?.streak.totalCheckins ?? card.number, isChinese: appState.language == .chinese)
                .presentationDetents([.large])
        }
        .sheet(isPresented: $showCardCollection) {
            CardCollectionView(isChinese: appState.language == .chinese)
        }
        .sheet(isPresented: $showMonthlyReport) {
            MonthlyReportView(month: currentMonthString)
        }
        // LibraryView 自身已带 NavigationStack（见 LibraryView.swift line 20），
        // 无论放在 tab 还是 sheet 里都直接调用即可，不要外面再包一层。
        .sheet(isPresented: $showLibrary) {
            LibraryView()
        }
        // 7 天体验卡到手：打卡页本来就会弹纪念卡，这里只做一次简短告知，
        // 不再另开庆祝页抢镜。
        .alert(AppState.tr("trial_granted_title"), isPresented: Binding(
            get: { trialGrantedUntil != nil },
            set: { if !$0 { trialGrantedUntil = nil } }
        )) {
            Button("OK") { trialGrantedUntil = nil }
        } message: {
            if let until = trialGrantedUntil {
                Text(AppState.tr("trial_granted_body", Self.trialDateText(until)))
            }
        }
        .alert(AppState.tr("Microphone access needed"), isPresented: $showSpeechPermissionDenied) {
            Button(AppState.tr("OK"), role: .cancel) {}
        } message: {
            Text(AppState.tr("Allow microphone and speech recognition in Settings to use voice input."))
        }
    }

    /// 体验卡到期日的展示文本（跟随 app 语言）
    private static func trialDateText(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        f.locale = Locale(identifier: AppState.currentLocaleId.hasPrefix("zh") ? "zh_Hans_CN" : "en_US")
        return f.string(from: date)
    }

    // MARK: - Signed out

    private var signedOutContent: some View {
        ScrollView {
            VStack(spacing: 20) {
                Spacer().frame(height: 30)
                Text("☯")
                    .font(.system(size: 56))
                Text("Daily Practice")
                    .font(.custom("Georgia", size: 24, relativeTo: .title2))
                    .fontWeight(.semibold)
                    .foregroundColor(DS.ink)
                Text("Read today's verse, reflect, and keep your streak. Sign in to sync across devices.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)

                // D1 延续：昨天在引导里定下的「今天的一件事」，今天打开继续看到
                yesterdayOneThingCard

                // 引导里已点过「我做到了」但还没登录：把这一步亮出来，登录即同步
                if OnboardingContinuity.hasDoneOneThingToday {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundColor(DS.bronzeDeep)
                        Text(AppState.tr("ob_pending_banner"))
                            .font(.footnote)
                            .foregroundColor(DS.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: DS.Radius.small)
                            .fill(DS.bronze.opacity(0.10))
                    )
                    .padding(.horizontal, 20)
                }

                // 未登录也能读今日经文：每日习惯的第一步不该被登录墙挡住。
                // 登录只负责「记录」——积累连续天数、跨设备同步、解锁师父指点。
                if let verse = appState.dailyVerse {
                    DailyVerseCard(verse: verse, isPersonalized: false)
                        .padding(.horizontal, 20)
                }

                SignInWithAppleButton(
                    .signIn,
                    onRequest: { request in
                        request.requestedScopes = [.fullName, .email]
                    },
                    onCompletion: { result in
                        Task {
                            _ = await authService.handleSignIn(result)
                        }
                    }
                )
                .signInWithAppleButtonStyle(.black)
                .frame(height: 52)
                .padding(.horizontal, 32)
                .disabled(authService.isAuthenticating)

                // build 39: Google Sign-In — same width as Apple button
                GoogleSignInButton(
                    action: {
                        Task {
                            _ = await authService.signInWithGoogle()
                        }
                    },
                    isLoading: authService.isAuthenticating
                )
                .padding(.horizontal, 32)

                if authService.isAuthenticating {
                    ProgressView()
                }

                if let err = authService.authError {
                    Text(err)
                        .font(.caption)
                        .foregroundColor(DS.cinnabar)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
            }
            .padding(.top, 40)
        }
        // 原来这里有 100pt 透明 safeAreaInset「躲 tab bar」。已删：内容本身就在
        // tab bar 的安全区内，这层是重复补偿。iPhone Duo 展开后 tab bar 移到右缘，
        // 它会变成底部死白。
        //
        // 展开态限宽：登录页是「☯ + 标题 + 两行说明 + 两个按钮」，铺满内屏宽后
        // 两个按钮拉成 1000pt 长的黑条。限到 560 居中；窄屏零变化。
        .readableColumn(max: 560)
    }

    /// 昨天的「今天的一件事」（引导 D1 延续）。今天已打卡则自动隐藏。
    @ViewBuilder
    private var yesterdayOneThingCard: some View {
        if let line = OnboardingContinuity.yesterdayOneThing,
           !(authService.isSignedIn && (status?.streak.todayDone ?? false)) {
            VStack(alignment: .leading, spacing: 8) {
                Text(AppState.tr("ob_d1_card_title"))
                    .eyebrowStyle()
                Text(line)
                    .font(DS.verse(17, relativeTo: .body))
                    .foregroundColor(DS.ink)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.card)
                    .fill(DS.bronze.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.card)
                    .stroke(DS.bronze.opacity(0.2), lineWidth: 1)
            )
            .padding(.horizontal, 20)
        }
    }

    // MARK: - Signed in content

    private var practiceContent: some View {
        ScrollView {
            VStack(spacing: 20) {
                // D1 延续：昨天那件事（已打卡后自动隐藏）
                yesterdayOneThingCard

                // Streak header
                streakHeader

                // 连续打卡 7 天 → 7 天 Pro 体验卡的进度（让用户看得见奖励）
                trialProgressBanner

                // 今日经文 —— 每日习惯的第一个动作。
                // 原先排在第 9 位：新用户要先划过补卡/分享/纪念册/月报/经藏/升级
                // 六张入口卡，才看到「今天该读什么」。首屏的主角必须是今日功课，
                // 其余入口都只是做完功课之后的分流。
                if let verse = appState.dailyVerse {
                    // plain：经文直接排在纸面上，不再套第 N 张卡片 ——
                    // 首屏需要的是「正文 vs 工具」两层，不是一列等重卡片。
                    DailyVerseCard(verse: verse, isPersonalized: appState.personalizedVerse != nil, plain: true)
                }

                // Day 4–7：个性化经文仍在免费窗口内。明确告知这是试用，
                // 并给出保留路径 —— 否则第 8 天突然消失时，用户感觉是被抽走了。
                if showPersonalizationTrialHint {
                    Text(AppState.tr("personalization_trial_hint"))
                        .font(.caption2)
                        .foregroundColor(DS.inkSoft)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                }

                // Source picker
                sourcePicker

                // Reflection input
                reflectionInput

                // Save / status
                if let today = status?.today, !isEditingToday {
                    savedStateCard(today)
                } else {
                    saveButton
                }

                // 打卡完成后才推小组件：此刻用户刚完成今日动作，
                // 「明天打开手机就能看到」是把习惯延续到主屏的最低成本路径。
                widgetGuideCard

                // Master guidance (Pro)
                if let today = status?.today {
                    masterGuidanceSection(today)
                }

                // Recent history
                if let checkins = status?.checkins, !checkins.isEmpty {
                    historySection(checkins)
                }

                // ── 做完今日功课之后才分流：补卡 / 分享 / 纪念册 / 月报 / 经藏 ──
                if showMoodRow {
                    moodRow
                }
                if showUpgradeBanner {
                    personalizedUpgradeBanner
                }
                streakActions
                cardCollectionEntry
                monthlyReportCard
                libraryEntry
            }
            .padding()
        }
        // 原来这里有 100pt 透明 safeAreaInset「躲 tab bar」。已删：ScrollView 本身就在
        // tab bar 的安全区内，这层是重复补偿。iPhone Duo 展开后 tab bar 移到右缘，
        // 它会变成底部死白。
        //
        // 展开态限宽：本页是一列卡片（连击头 + 心情 chip + 入口卡 + 经文卡 +
        // 输入框 + 历史），铺满内屏宽后每张卡都拉成横条。限到 680 居中；窄屏零变化。
        // 排在 `.overlay` 之前，错误横幅一并居中。
        .readableColumn(max: 680)
        .overlay(alignment: .top) {
            if errorMessage != nil {
                errorBanner
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { dismissKeyboard() }
                    .fontWeight(.semibold)
            }
        }
    }

    // MARK: - Sections

    /// 连续打卡 7 天 → 7 天 Pro 体验卡（终身一次）的进度曝光。
    /// 这是「让用户看得见」的主入口：不显示进度，用户根本不知道打卡能换来什么。
    @ViewBuilder
    private var trialProgressBanner: some View {
        let streak = status?.streak.currentStreak ?? 0
        // 已是 Pro（含体验期内）或已领过 → 不显示，
        // 否则等于在承诺一个不会再兑现的奖励。
        if !subscriptionManager.isPro && !subscriptionManager.hasClaimedTrial {
            HStack(spacing: 12) {
                Image(systemName: "gift")
                    .font(.title3)
                    .foregroundColor(DS.bronze)

                VStack(alignment: .leading, spacing: 3) {
                    Text(AppState.tr("trial_progress_title"))
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundColor(DS.ink)
                    Text(AppState.tr("trial_progress_fmt",
                                     min(streak, Self.trialStreakGoal), Self.trialStreakGoal))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    // 第 3 天的纪念卡里程碑提前说：Day 1 就得有一个够得着的短期目标。
                    // 只讲「连续 7 天」对新人太远，等于没有目标。
                    if streak < 3 {
                        Text(AppState.tr("milestone_3_hint"))
                            .font(.caption2)
                            .foregroundColor(DS.bronze)
                    }
                }

                Spacer()

                Text("\(min(streak, Self.trialStreakGoal))/\(Self.trialStreakGoal)")
                    .font(.footnote)
                    .fontWeight(.semibold)
                    .foregroundColor(DS.bronze)
                    .monospacedDigit()
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 14)
            .background(DS.paperHi)
            .cornerRadius(14)
        }
    }

    private var streakHeader: some View {
        HStack(spacing: 16) {
            VStack(spacing: 2) {
                // 修设计审计 2026-09-02 QW4：🔥 emoji 偏 child-ish 风格、与「修行」主题不搭。
                // 换 SF Symbol flame.fill + bronze 调色，保留「火」符号但更克制、东亚。
                Image(systemName: "flame.fill")
                    .font(.title2)
                    .foregroundColor(DS.bronze)
                Text("\(status?.streak.currentStreak ?? 0)")
                    .font(.custom("Georgia", size: 32, relativeTo: .largeTitle))
                    .fontWeight(.bold)
                    .foregroundColor(DS.ink)
                    // 数字每天变，不加等宽数字时 1→10 会横向跳动
                    .monospacedDigit()
                Text(AppState.tr("streak_days"))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity)

            Divider().frame(height: 40)

            VStack(spacing: 4) {
                Text(AppState.tr("best_streak"))
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text("\(status?.streak.longestStreak ?? 0) \(AppState.tr("days"))")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                Text(AppState.tr("total_checkins_fmt", status?.streak.totalCheckins ?? 0))
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity)

            Divider().frame(height: 40)

            VStack(spacing: 4) {
                Text(AppState.tr("today"))
                    .font(.caption)
                    .foregroundColor(.secondary)
                Image(systemName: (status?.streak.todayDone ?? false) ? "checkmark.seal.fill" : "circle")
                    .font(.title3)
                    // 修设计审计 2026-09-02 Blocker 3：iOS 系统绿跟 bronze 暖色系跳戏。
                    // 改 DS.sage（鼠尾草绿），保留「成功」语义但融入宣纸调色板。
                    .foregroundColor((status?.streak.todayDone ?? false) ? DS.sage : .secondary)
                // 原来这里是「登录账号名」，对每日习惯没有任何推动：用户要的是
                // 「我今天做没做」。改成明确的状态，未完成时朱砂色提示「待打卡」。
                Text((status?.streak.todayDone ?? false)
                     ? AppState.tr("practice_done_short")
                     : AppState.tr("practice_pending"))
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .foregroundColor((status?.streak.todayDone ?? false) ? DS.sage : DS.cinnabar)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.vertical, 12)
        .background(DS.paperHi)
        .cornerRadius(14)
    }

    // MARK: - Streak actions (补卡 + 分享)

    private var streakActions: some View {
        HStack(spacing: 12) {
            if let bf = status?.backfill, bf.available, !(status?.streak.todayDone ?? false) {
                Button(action: openBackfill) {
                    Label(AppState.tr("Backfill"), systemImage: "calendar.badge.plus")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(DS.ink.opacity(0.045))
                        .cornerRadius(20)
                }
            }
            Button(action: shareStreak) {
                Label(AppState.tr("Share"), systemImage: "square.and.arrow.up")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(DS.ink.opacity(0.045))
                    .cornerRadius(20)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }

    // MARK: - 纪念册入口（打卡收集 81 张道德经卡）

    private var cardCollectionEntry: some View {
        let owned = CommemorativeCardSeries.ownedCount
        return Button(action: { showCardCollection = true }) {
            HStack(spacing: 12) {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.title3)
                    .foregroundColor(DS.cinnabar)
                VStack(alignment: .leading, spacing: 2) {
                    Text(AppState.tr("card_collection"))
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundColor(DS.ink)
                    Text(AppState.tr("card_collection_progress_fmt", owned, CommemorativeCardSeries.total))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary.opacity(0.5))
            }
            .padding(14)
            .background(DS.paperHi)
            .cornerRadius(14)
        }
        .buttonStyle(.plain)
    }

    /// 本次打卡/补卡若解锁了新纪念卡 → 从未拥有的章号里随机发一张并立即揭示。
    /// 已拥有张数上限 = min(total_checkins, 81)，由服务端打卡数推导；
    /// 同一天编辑感悟（total 不变）不会重复弹；只从用户主动动作的回调里调用，
    /// 避免与 loadStatus 触发的 milestone sheet 同帧争抢 present。
    private func presentNewCardIfUnlocked() {
        guard let total = status?.streak.totalCheckins else { return }
        let target = CommemorativeCardSeries.unlockedCount(totalCheckins: total)
        guard let card = CommemorativeCardSeries.grantRandomUnownedCard(targetCount: target) else { return }
        newCard = card
    }

    private func openBackfill() {
        // 免费版每月也有 1 次补卡（断签护符），不再直接弹付费墙。
        // 用满名额后服务端返回 409，由 BackfillView 把原因显示出来。
        showBackfill = true
    }

    private func shareStreak() {
        // 分享对全部用户开放：连击卡是最强裂变素材，卡内已画下载二维码（ShareCardView）
        let days = status?.streak.currentStreak ?? 0
        let verse = appState.dailyVerse.map { $0.localizedVerse } ?? ""
        shareCardContent = ShareCardContent(
            title: String(format: AppState.tr("streak_days_fmt"), days),
            verse: verse,
            note: "",
            subtitle: AppState.tr("share_card_subtitle"),
            attribution: referralAttribution(days: days)
        )
    }

    // MARK: - Milestone detection

    private func checkMilestone() {
        guard let streak = status?.streak else { return }
        let current = streak.currentStreak
        guard current > 0 else { return }
        let shown = Set(UserDefaults.standard.array(forKey: "shownMilestones") as? [Int] ?? [])
        guard let reached = MilestoneInfo.all.filter({ $0.days <= current }).last,
              !shown.contains(reached.days) else { return }
        milestone = reached
        var updated = shown
        updated.insert(reached.days)
        UserDefaults.standard.set(Array(updated), forKey: "shownMilestones")
    }

    private func shareMilestone(_ m: MilestoneInfo) {
        // 分享对全部用户开放：里程碑庆祝的自然转发不设 Pro 门槛（卡内含下载二维码）
        let zh = appState.language == .chinese
        shareCardContent = ShareCardContent(
            title: String(format: AppState.tr("streak_days_fmt"), m.days),
            verse: zh ? m.quoteZh : m.quoteEn,
            note: zh ? m.titleZh : m.titleEn,
            subtitle: AppState.tr("share_card_subtitle"),
            attribution: referralAttribution(days: m.days)
        )
    }

    /// 社交裂变署名：build 34 新增。匿名用户不署名。
    private func referralAttribution(days: Int) -> String? {
        let handle: String
        if let name = AuthService.shared.user?.display_name, !name.isEmpty {
            handle = name
        } else {
            return nil
        }
        return String(format: AppState.tr("referral_footer_fmt"), handle, days)
    }

    private var monthlyReportCard: some View {
        Button {
            if subscriptionManager.isPro {
                showMonthlyReport = true
            } else {
                subscriptionManager.openPaywall(.monthlyReport)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "chart.line.uptrend.xyaxis")
                    .font(.title3)
                    .foregroundColor(DS.bronze)
                VStack(alignment: .leading, spacing: 2) {
                    Text(AppState.tr("monthly_report"))
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundColor(DS.ink)
                    Text(subscriptionManager.isPro
                         ? AppState.tr("monthly_report_hint")
                         : AppState.tr("monthly_report_locked"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                if !subscriptionManager.isPro {
                    Image(systemName: "lock.fill")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .padding(14)
            .background(DS.paperHi)
            .cornerRadius(14)
        }
    }

    private var currentMonthString: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: Date())
    }

    // MARK: - 经藏入口
    // 2026-09-02 QW2 曾把 Library 从底 tab 迁到这里；2026-09-10 用户决定恢复底 tab
    // （理由见 ContentView：Library 是 Pro 核心资产，藏二级入口用户看不见）。
    // 此入口**保留**，形成「tab 常驻 + Practice 场景入口」双通道。

    private var libraryEntry: some View {
        Button(action: { showLibrary = true }) {
            HStack(spacing: 12) {
                Image(systemName: "books.vertical")
                    .font(.title3)
                    .foregroundColor(DS.indigo)
                VStack(alignment: .leading, spacing: 2) {
                    Text(AppState.tr("Library"))
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundColor(DS.ink)
                    Text(AppState.tr("library_subtitle"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary.opacity(0.5))
            }
            .padding(14)
            .background(DS.paperHi)
            .cornerRadius(14)
        }
        .buttonStyle(.plain)
    }

    // MARK: - build 50: Personalized Daily Verse (mood row + upgrade banner)

    /// 已签到 且 (Pro 或 Day 1-3 free trial) 才显 mood row
    private var showMoodRow: Bool {
        guard authService.isSignedIn else { return false }
        return subscriptionManager.isPro || PersonalizedDailyVerseService.isInFreeTrial()
    }

    /// Day 4–7 的衔接提示：还在免费窗口内，但要说清楚「为什么现在能用」。
    private var showPersonalizationTrialHint: Bool {
        guard authService.isSignedIn, !subscriptionManager.isPro else { return false }
        let day = PersonalizedDailyVerseService.daysSinceInstall()
        return day >= 3 && day < PersonalizedDailyVerseService.freePersonalizationDays
    }

    /// 已签到 且 非 Pro 且 非 trial → Day 8+ 显升级 banner（免费个性化窗口已延长到 7 天）
    private var showUpgradeBanner: Bool {
        guard authService.isSignedIn else { return false }
        return !subscriptionManager.isPro && !PersonalizedDailyVerseService.isInFreeTrial()
    }

    private var moodRowBinding: Binding<Mood?> {
        Binding(
            get: { appState.todaysMood },
            set: { newValue in
                appState.todaysMood = newValue
                PersonalizedDailyVerseService().saveTodaysMood(newValue)
                // 重评估个性化 verse:mood 变化但 cache 非空时不会重 LLM(节省 Pro 50/天)
                Task { await loadPersonalizedVerseIfEligible() }
            }
        )
    }

    private var moodRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            MoodChipRow(selected: moodRowBinding)
            if appState.personalizedVerse == nil && !appState.personalizedVerseFailedToday {
                Text(AppState.tr("mood_row_hint"))
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
    }

    private var personalizedUpgradeBanner: some View {
        Button(action: { subscriptionManager.openPaywall(.personalizedDailyVerse) }) {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .font(.title3)
                    .foregroundColor(DS.cinnabar)
                VStack(alignment: .leading, spacing: 2) {
                    Text(AppState.tr("personalized_verse_upsell_title"))
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundColor(DS.ink)
                    Text(AppState.tr("personalized_verse_upsell_sub"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                Text(AppState.tr("Upgrade"))
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(DS.cinnabar)
            }
            .padding(14)
            .background(DS.cinnabar.opacity(0.06))
            .cornerRadius(14)
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(DS.cinnabar.opacity(0.25), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var sourcePicker: some View {
        HStack(spacing: 10) {
            // 图标一律用 SF Symbols，只有 ☯ 保留字形 —— 它是品牌符号，
            // 换成任何系统图标都会丢掉这层意思。原来是 📖 和 ☯ 混排，
            // 彩色 emoji 和单色符号摆在一起，同一行两种笔触。
            sourceChip("book.closed.fill", isSymbol: true,
                       AppState.tr("read_verse"), selected: source == "verse") {
                source = "verse"
            }
            sourceChip("☯", isSymbol: false,
                       AppState.tr("seek_wisdom_short"), selected: source == "wisdom") {
                source = "wisdom"
            }
        }
    }

    private func sourceChip(_ icon: String, isSymbol: Bool, _ label: String,
                            selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isSymbol {
                    Image(systemName: icon)
                        .font(.caption)
                } else {
                    Text(icon)
                }
                Text(label)
                    .font(.subheadline)
                    .fontWeight(selected ? .semibold : .regular)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(selected ? DS.ink : DS.ink.opacity(0.045))
            .foregroundColor(selected ? DS.paperHi : DS.ink)
            .cornerRadius(DS.Radius.card)
        }
    }

    private var reflectionInput: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Your Reflection")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.secondary)
                    .textCase(.uppercase)
                Spacer()
                Text(AppState.tr("write_once_daily"))
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            ZStack(alignment: .topLeading) {
                if reflection.isEmpty {
                    Text(AppState.tr("reflection_placeholder"))
                        .foregroundColor(.secondary.opacity(0.6))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                }
                TextEditor(text: $reflection)
                    .font(.body)
                    .frame(minHeight: 110)
                    .padding(8)
                    .scrollContentBackground(.hidden)
                    .background(DS.ink.opacity(0.045))
                    .cornerRadius(DS.Radius.card)

                // 语音输入 —— 与求取智慧页同一交互：按钮压在编辑区右下角
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        micButton
                    }
                }
                .padding(10)
            }

            if speechService.isRecording {
                HStack(spacing: 6) {
                    Circle()
                        .fill(DS.cinnabar)
                        .frame(width: 8, height: 8)
                    Text(AppState.tr("Recording…"))
                        .font(.caption)
                        .foregroundColor(DS.cinnabar)
                }
                .transition(.opacity)
            }

            // 快捷感悟：想打卡但一时写不出话 —— 点一下填入，之后仍可编辑。
            // 不绕过后端「感悟不能为空」的校验，也不让用户卡在空白输入框前放弃。
            if reflection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Self.quickReflectionKeys, id: \.self) { key in
                            Button(AppState.tr(key)) {
                                reflection = AppState.tr(key)
                            }
                            .font(.caption)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(DS.ink.opacity(0.05))
                            .foregroundColor(DS.inkSoft)
                            .clipShape(Capsule())
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: speechService.isRecording)
    }

    /// 快捷感悟文案的本地化 key；点选即用，降低「今天不知道写什么」的放弃率。
    private static let quickReflectionKeys = [
        "quick_reflect_1", "quick_reflect_2", "quick_reflect_3", "quick_reflect_4",
    ]

    // MARK: - Voice Input (写感悟)

    private var micButton: some View {
        Button(action: toggleRecording) {
            Image(systemName: speechService.isRecording ? "stop.fill" : "mic.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(speechService.isRecording ? DS.paperHi : DS.bronze)
                .frame(width: 34, height: 34)
                .background(
                    Circle().fill(speechService.isRecording ? DS.cinnabar : DS.paperHi)
                )
                .overlay(
                    Circle().stroke(DS.bronze.opacity(0.35), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(AppState.tr(speechService.isRecording ? "Stop recording" : "Voice input"))
        .opacity(speechService.isAvailable ? 1 : 0.4)
        .disabled(!speechService.isAvailable)
    }

    /// 识别结果追加到感悟末尾（不覆盖用户已写的字）。
    private func toggleRecording() {
        if speechService.isRecording {
            let transcript = speechService.stopRecording()
            let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if reflection.isEmpty {
                reflection = trimmed
            } else {
                reflection += " " + trimmed
            }
        } else {
            Task {
                guard await SpeechService.requestPermission() else {
                    showSpeechPermissionDenied = true
                    return
                }
                if !speechService.startRecording(localeId: appState.language.localeId) {
                    errorMessage = AppState.tr("Speech recognition isn't available here.")
                }
            }
        }
    }

    private var saveButton: some View {
        Button(action: savePractice) {
            HStack(spacing: 12) {
                if isSaving {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.white)
                } else {
                    Image(systemName: "checkmark.seal")
                }
                Text(AppState.tr("complete_practice"))
                    .fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(reflection.trimmingCharacters(in: .whitespaces).isEmpty
                        ? Color.gray.opacity(0.3)
                        : DS.ink)
            .foregroundColor(reflection.trimmingCharacters(in: .whitespaces).isEmpty ? .secondary : .white)
            .cornerRadius(14)
        }
        .disabled(reflection.trimmingCharacters(in: .whitespaces).isEmpty || isSaving)
    }

    private func savedStateCard(_ today: Checkin) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(AppState.tr("practice_done_today"), systemImage: "checkmark.seal.fill")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    // 修设计审计 2026-09-02 Blocker 3：.green → DS.sage
                    .foregroundColor(DS.sage)
                Spacer()
                Button {
                    // Allow rewriting today's reflection
                    reflection = today.reflection
                    isEditingToday = true
                } label: {
                    Text(AppState.tr("edit"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        // 触摸目标补到 44pt 左右：原来只有文字本身那么大
                        .padding(.vertical, 10)
                        .padding(.horizontal, 8)
                        .contentShape(Rectangle())
                }
            }
            Text(today.reflection)
                .font(.custom("Georgia", size: 15, relativeTo: .body))
                .foregroundColor(DS.inkSoft)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DS.paperHi)
                .cornerRadius(DS.Radius.small)

            // 打卡后的「明天见」：说清楚几点见、再坚持会得到什么。
            // 只弹纪念卡的话，用户对明天没有任何预期，D2 能不能回来全靠运气。
            if let streak = status?.streak {
                HStack(spacing: 6) {
                    Image(systemName: "sunrise")
                        .font(.caption)
                        .foregroundColor(DS.bronze)
                    Text(tomorrowPromiseText(streak))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding()
        // 修设计审计 2026-09-02 Blocker 3：打卡完成态背景 .green 0.06 → DS.sageSoft 0.06
        .background(DS.sageSoft.opacity(0.06))
        .cornerRadius(14)
    }

    /// 打卡完成后的主屏小组件引导。只出现一次：装过组件、或用户主动关掉，都不再打扰。
    @ViewBuilder
    private var widgetGuideCard: some View {
        if (status?.streak.todayDone ?? false) && !widgetGuideDismissed && !widgetInstalled {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: "rectangle.stack.badge.plus")
                        .font(.title3)
                        .foregroundColor(DS.bronze)
                    Text(AppState.tr("widget_guide_title"))
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundColor(DS.ink)
                    Spacer()
                    Button {
                        widgetGuideDismissed = true
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.secondary)
                            // FINDING-004：原来 padding(8) 只有约 28pt 命中区。
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(AppState.tr("Close"))
                }
                Text(AppState.tr("widget_guide_body"))
                    .font(.caption)
                    .foregroundColor(DS.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // 与同屏其它卡片一致：paperHi 平底 + 圆角 14 + 12/14 内边距
            // （本屏 10 张卡片都是这个形制，DS.paperCard 的圆角 6 + 描边反而是少数派，
            //   token 漂移已单列为 FINDING-011，不在这一张卡上单独改。）
            .padding(.vertical, 12)
            .padding(.horizontal, 14)
            .background(DS.paperHi)
            .cornerRadius(14)
        }
    }

    private func checkWidgetInstalled() {
        WidgetCenter.shared.getCurrentConfigurations { result in
            if case .success(let widgets) = result {
                DispatchQueue.main.async {
                    widgetInstalled = widgets.contains { $0.kind == "TaoMindWidget" }
                }
            }
        }
    }

    /// 明天见：时间点取用户设置的提醒时段，并把 3 天 / 7 天两个奖励节点一次说清。
    private func tomorrowPromiseText(_ streak: Streak) -> String {
        let hour = NotificationService.reminderWindow.hour
        let next = streak.currentStreak + 1
        if next == 3 {
            return String(format: AppState.tr("tomorrow_promise_card_fmt"), hour)
        }
        if next == 7 {
            return String(format: AppState.tr("tomorrow_promise_trial_fmt"), hour)
        }
        return String(format: AppState.tr("tomorrow_promise_fmt"), hour)
    }

    @ViewBuilder
    private func masterGuidanceSection(_ today: Checkin) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(AppState.tr("master_guidance"), systemImage: "person.crop.circle.badge.questionmark")
                    .font(.headline)
                    .foregroundColor(DS.ink)
                Spacer()
                if !subscriptionManager.isPro {
                    Image(systemName: "lock.fill")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            // Master's guidance (current session or persisted)
            if let current = currentFeedback {
                masterBubble(current)
            }

            // Ask button — only when no guidance yet
            if currentFeedback == nil {
                if subscriptionManager.isPro {
                    askMasterButton(title: AppState.tr("ask_master"), showsTaste: false)
                } else if !weeklyFreeMasterUsed {
                    askMasterButton(title: AppState.tr("master_free_try"), showsTaste: true)
                } else {
                    lockedMasterButton
                }
            }

            // Follow-up conversation — appears once guidance exists
            if currentFeedback != nil {
                followUpSection
            }
        }
        .padding(.vertical, 6)
    }

    // MARK: - Master guidance helpers

    private var currentFeedback: String? {
        if let f = feedback, !f.isEmpty { return f }
        if let mf = status?.today?.master_feedback, !mf.isEmpty { return mf }
        return nil
    }

    private func masterBubble(_ text: String) -> some View {
        Text(text)
            .font(.custom("Georgia", size: 15, relativeTo: .body))
            .foregroundColor(DS.inkSoft)
            .lineSpacing(6)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DS.paperHi)
            .cornerRadius(DS.Radius.small)
    }

    private func askMasterButton(title: String, showsTaste: Bool) -> some View {
        Button(action: askMaster) {
            HStack(spacing: 10) {
                if isAskingMaster {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.white)
                } else {
                    Image(systemName: showsTaste ? "sparkles" : "wand.and.stars")
                }
                Text(title)
                    .fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(DS.ink)
            .foregroundColor(.white)
            .cornerRadius(DS.Radius.card)
        }
        .disabled(isAskingMaster)
    }

    private var lockedMasterButton: some View {
        Button(action: { subscriptionManager.openPaywall(.masterFeedback) }) {
            HStack(spacing: 10) {
                Image(systemName: "lock.fill")
                    .font(.caption)
                Text(AppState.tr("master_locked"))
                    .font(.subheadline)
                Spacer()
                Text(AppState.tr("Upgrade"))
                    .font(.subheadline)
                    .fontWeight(.semibold)
            }
            .padding(14)
            .background(DS.ink.opacity(0.045))
            .foregroundColor(.secondary)
            .cornerRadius(DS.Radius.card)
        }
    }

    // MARK: - Free tier master taste (每周 1 次免费名师指点)

    private var weeklyMasterKey: String {
        let comps = Calendar(identifier: .gregorian).dateComponents([.yearForWeekOfYear, .weekOfYear], from: Date())
        return "\(comps.yearForWeekOfYear ?? 0)-\(comps.weekOfYear ?? 0)"
    }

    private var weeklyFreeMasterUsed: Bool {
        UserDefaults.standard.string(forKey: "weeklyFreeMasterUsedKey") == weeklyMasterKey
    }

    private func markWeeklyFreeMasterUsed() {
        UserDefaults.standard.set(weeklyMasterKey, forKey: "weeklyFreeMasterUsedKey")
    }

    // MARK: - Follow-up chat (名师追问)

    @ViewBuilder
    private var followUpSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if subscriptionManager.isPro {
                ForEach(chatMessages) { msg in
                    chatBubble(msg)
                }
                HStack(spacing: 8) {
                    TextField(AppState.tr("master_followup_placeholder"), text: $chatInput, axis: .vertical)
                        .font(.body)
                        .lineLimit(1...4)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(DS.ink.opacity(0.045))
                        .cornerRadius(DS.Radius.card)
                    Button(action: sendChat) {
                        if isSendingChat {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .tint(DS.paperHi)
                                .frame(width: 36, height: 36)
                        } else {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.title2)
                                .foregroundColor(
                                    chatInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                        ? DS.inkFaint.opacity(0.4)   // FINDING-009：原来内联系统灰
                                        : DS.ink
                                )
                        }
                    }
                    // FINDING-007：图标按钮默认 VoiceOver 只念「按钮」
                    .accessibilityLabel(AppState.tr("send"))
                    .disabled(chatInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSendingChat)
                }
            } else {
                // Locked follow-up — the conversion moment
                Button(action: { subscriptionManager.openPaywall(.masterFollowup) }) {
                    HStack(spacing: 10) {
                        Image(systemName: "bubble.left.and.bubble.right.fill")
                            .font(.caption)
                        Text(AppState.tr("master_followup_locked"))
                            .font(.subheadline)
                        Spacer()
                        Text(AppState.tr("Upgrade"))
                            .font(.subheadline)
                            .fontWeight(.semibold)
                    }
                    .padding(14)
                    .background(DS.ink.opacity(0.045))
                    .foregroundColor(.secondary)
                    .cornerRadius(DS.Radius.card)
                }
            }
        }
    }

    private func chatBubble(_ msg: ChatMessage) -> some View {
        let isUser = msg.role == "user"
        return HStack(spacing: 10) {
            if isUser { Spacer(minLength: 48) }
            Text(msg.content)
                .font(.custom("Georgia", size: 15, relativeTo: .body))
                .foregroundColor(isUser ? .white : DS.inkSoft)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(isUser ? DS.ink : DS.paperHi)
                .cornerRadius(14)
            if !isUser { Spacer(minLength: 48) }
        }
        .frame(maxWidth: .infinity)
    }

    private func persistChat(for checkinId: Int) {
        let key = "masterChat.\(checkinId)"
        if let data = try? JSONEncoder().encode(chatMessages) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private func loadChat(for checkinId: Int) {
        let key = "masterChat.\(checkinId)"
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([ChatMessage].self, from: data) {
            chatMessages = saved
        }
    }

    private func historySection(_ checkins: [Checkin]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(AppState.tr("recent_practice"))
                .font(.headline)
                .foregroundColor(DS.ink)

            ForEach(Array(checkins.prefix(7))) { checkin in
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        // 修设计审计 2026-09-02 Blocker 3：.green → DS.sage
                        .foregroundColor(DS.sage)
                        .font(.subheadline)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(checkin.checkin_date)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text(checkin.reflection)
                            .font(.caption)
                            .foregroundColor(.primary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if checkin.master_feedback != nil && !(checkin.master_feedback ?? "").isEmpty {
                        Image(systemName: "person.crop.circle")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private var errorBanner: some View {
        HStack {
            Image(systemName: "exclamationmark.triangle")
                .foregroundColor(.orange)
            Text(errorMessage ?? "")
                .font(.callout)
                .foregroundColor(.secondary)
            Spacer()
        }
        .padding()
        .background(Color.orange.opacity(0.08))
        .cornerRadius(DS.Radius.card)
        .padding(.horizontal)
    }

    // MARK: - Actions

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func loadStatus() async {
        isLoading = true
        defer { isLoading = false }
        errorMessage = nil
        do {
            status = try await service.fetchStatus()
            // 连击状态同步给主屏 Widget（打卡/断签后立刻可见）
            if let s = status {
                WidgetSharedStore.publishStreak(s.streak.currentStreak, done: s.streak.todayDone)
            }
            // Sync the persisted feedback into today's checkin if present
            if let today = status?.today, let fb = today.master_feedback, !fb.isEmpty {
                feedback = fb
                loadChat(for: today.id)
            }
            checkMilestone()
        } catch {
            errorMessage = error.localizedDescription
        }
        // build 50: status 拿到后用最近 7 天 reflection 重 LLM(只首次,后续 cache 命中)
        await loadPersonalizedVerseIfEligible()
    }

    /// build 50: 拉今日个性化 verse。已签到 + (Pro 或 trial) 才执行。
    /// service 内部有 cache 命中短路 + 50/天 Pro 额度保护,放心反复调。
    private func loadPersonalizedVerseIfEligible() async {
        let svc = PersonalizedDailyVerseService()
        guard svc.isEligible() else {
            // 目标语言没有内容就退回 base verse（否则中文界面会停在英文槽）
            appState.restoreBaseVerseIfNeeded()
            return
        }
        let reflections = (status?.checkins ?? [])
            .prefix(7)
            .map { $0.reflection }
        do {
            let verse = try await svc.fetchTodaysPersonalizedVerse(
                mood: appState.todaysMood,
                recentReflections: Array(reflections),
                userIntent: appState.userIntent,
                language: appState.language.rawValue
            )
            appState.dailyVerse = verse
            appState.personalizedVerse = verse
            appState.personalizedVerseFailedToday = false
        } catch {
            appState.personalizedVerseFailedToday = true
            appState.restoreBaseVerseIfNeeded()
        }
    }

    private func savePractice() {
        let text = reflection.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        isSaving = true
        Task {
            do {
                let verseText = appState.dailyVerse.map {
                    "\($0.source) · \($0.localizedChapter): \($0.localizedVerse)"
                } ?? ""
                let result = try await service.saveCheckin(
                    source: source,
                    verseText: verseText,
                    reflection: text,
                    intent: appState.userIntent
                )
                await MainActor.run {
                    // 留存埋点：没有这条就算不出 D1/D3 曲线，任何留存改动都无从判断
                    Analytics.checkinCompleted(streak: result.streak.currentStreak)
                    // 首次打卡单独记一条（换算首日→首次打卡的转化）
                    OnboardingContinuity.markFirstCheckinIfNeeded(intent: appState.userIntent ?? "")
                    status = CheckinListResponse(checkins: status?.checkins ?? [], today: result.checkin, streak: result.streak, backfill: status?.backfill)
                    reflection = ""
                    isEditingToday = false
                    errorMessage = nil
                    // 打卡成功随即揭示新纪念卡（第 N 次打卡 = 第 N 章）
                    presentNewCardIfUnlocked()
                    // 连续打卡 3 天弹评分：用户在养成习惯 → 此时满意度最高
                    ReviewPromptService.shared.promptOnStreak(result.streak.currentStreak)

                    // 连续 7 天的 7 天 Pro 体验卡：本地解锁 UI + 告知用户。
                    // 必须显式解析并 applyTrial —— 客户端 isPro 读的是 RevenueCat
                    // entitlement，服务端写的 pro_until 它不认，不处理的话
                    // 用户拿到了卡界面照样全锁着。
                    if let raw = result.trial_granted_until,
                       let until = ISO8601DateFormatter().date(from: raw) {
                        subscriptionManager.applyTrial(until: until)
                        trialGrantedUntil = until
                        // 拿到体验卡是满意度峰值：此刻求评分，比第 3 天的连击更容易拿到正面评价
                        ReviewPromptService.shared.promptAfterTrial()
                    }
                }
                // 打卡成功后重排习惯通知（今日已完成 → 18:00 预警/19:00 激励应取消）
                await NotificationService.shared.scheduleHabitNotifications()
            } catch {
                await MainActor.run { errorMessage = error.localizedDescription }
            }
            isSaving = false
        }
    }

    private func askMaster() {
        guard let today = status?.today else { return }
        // Free tier: one free master guidance per week — beyond that, paywall
        if !subscriptionManager.isPro && weeklyFreeMasterUsed {
            subscriptionManager.openPaywall(.masterFeedback)
            return
        }
        isAskingMaster = true
        Task {
            do {
                let language = appState.language.rawValue
                let result = try await service.requestFeedback(checkinId: today.id, language: language)
                await MainActor.run {
                    feedback = result.feedback
                    // Only consume the free taste when the server actually generated
                    // new feedback (not a cached replay of a previous guidance).
                    if !subscriptionManager.isPro && result.cached != true {
                        markWeeklyFreeMasterUsed()
                    }
                    errorMessage = nil
                }
            } catch {
                await MainActor.run { errorMessage = localizedMessage(for: error) }
            }
            isAskingMaster = false
        }
    }

    /// APIError → 本地化文案。View 层专用：AppState 是 @MainActor，
    /// 不能在 APIError.errorDescription（nonisolated）里调 AppState.tr。
    /// 2026-09-10：429 额度用尽原样走 localizedDescription 会显示英文兜底，
    /// 中文用户看不懂，故在此映射。
    private func localizedMessage(for error: Error) -> String {
        if let apiError = error as? APIError, case .quotaExceeded = apiError {
            return AppState.tr("quota_reached_generic")
        }
        return error.localizedDescription
    }

    private func sendChat() {
        guard let today = status?.today else { return }
        let text = chatInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSendingChat else { return }
        chatInput = ""
        chatMessages.append(ChatMessage(role: "user", content: text))
        isSendingChat = true
        Task {
            do {
                let history = Array(chatMessages.dropLast())
                let result = try await service.sendMasterChat(
                    checkinId: today.id,
                    message: text,
                    history: history,
                    language: appState.language.rawValue
                )
                await MainActor.run {
                    chatMessages.append(ChatMessage(role: "master", content: result.reply))
                    persistChat(for: today.id)
                    errorMessage = nil
                }
            } catch {
                await MainActor.run { errorMessage = localizedMessage(for: error) }
            }
            isSendingChat = false
        }
    }
}
