import SwiftUI

// MARK: - Seek Wisdom View

struct SeekWisdomView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var subscriptionManager: SubscriptionManager
    @State private var question: String = ""
    @State private var selectedScenario: ScenarioType = .business_decision
    @State private var temperature: Double = 0.7
    @State private var isSeeking = false
    @State private var result: WisdomResponse?
    @State private var errorMessage: String?
    /// 额度用尽（HTTP 429）——与网络错误分开展示，2026-09-10 加。
    /// 之前额度用完显示「检查你的网络」，用户排查不到原因。
    @State private var quotaExceeded = false
    @State private var showDailyVerse = true
    @State private var showSpeechPermissionDenied = false
    @StateObject private var speechService = SpeechService()

    private let api = APIClient()

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                // MARK: - Daily Verse Banner
                //
                // 2026-10-01 修：原实现把 onTapGesture 挂在整张卡片上，点任意处
                // （含经文正文）都 toggle showDailyVerse → 卡片被 if 直接移除，
                // 且页面上没有恢复入口，用户当场找不回来。
                // 现改为「展开态 ↔ 收起态」两分支：收起后留一条可点回来的细横条，
                // 展开态只保留角落里一个独立的收起按钮，正文区域不再响应点击。
                if let verse = appState.dailyVerse {
                    let isPersonalized = appState.personalizedVerse != nil
                    if showDailyVerse {
                        DailyVerseCard(verse: verse, isPersonalized: isPersonalized)
                            .overlay(alignment: .topTrailing) {
                                collapseButton
                            }
                            .transition(.opacity)
                    } else {
                        collapsedVerseBar(verse: verse, isPersonalized: isPersonalized)
                            .transition(.opacity)
                    }
                }

                // MARK: - Header
                VStack(spacing: 6) {
                    Text(AppState.tr("seek_eyebrow"))
                        .eyebrowStyle()
                    Text("Seek Wisdom")
                        .font(DS.verse(28, relativeTo: .title))
                        .fontWeight(.semibold)
                        .foregroundColor(DS.ink)
                    Text("Describe your situation. Receive ancient guidance.")
                        .font(.subheadline)
                        .foregroundColor(DS.inkSoft)

                    // Free tier usage indicator
                    if !subscriptionManager.isPro {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.caption2)
                            Text(usageText)
                                .font(.caption)
                        }
                        .foregroundColor(.secondary)
                        .padding(.top, 2)
                    }
                }
                .padding(.top, 8)

                // MARK: - Scenario Picker
                VStack(alignment: .leading, spacing: 8) {
                    Text("Context")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundColor(.secondary)
                        .textCase(.uppercase)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(ScenarioType.allCases) { scenario in
                                ScenarioChip(
                                    scenario: scenario,
                                    isSelected: selectedScenario == scenario
                                ) {
                                    withAnimation { selectedScenario = scenario }
                                }
                            }
                        }
                        // 修设计审计 2026-09-02 QW3：场景 chip 组末尾留 16pt padding，
                        // 修"Career" chip 被切边缘。
                        .padding(.trailing, 16)
                    }

                    Text(AppState.tr("ob_intent_\(selectedScenario.apiValue)"))
                        .font(.footnote)
                        .foregroundStyle(DS.ink.opacity(0.6))
                        .animation(.easeInOut(duration: 0.2), value: selectedScenario)
                }

                // MARK: - Question Input
                VStack(alignment: .leading, spacing: 8) {
                    Text("Your Situation")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundColor(.secondary)
                        .textCase(.uppercase)

                    ZStack(alignment: .topLeading) {
                        if question.isEmpty {
                            Text(AppState.tr("Describe what you're facing... e.g., \n\"My team is burning out from constant deadlines...\""))
                                .foregroundColor(.secondary.opacity(0.6))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 12)
                        }
                        TextEditor(text: $question)
                            .font(.body)
                            .frame(minHeight: 120)
                            .padding(8)
                            .scrollContentBackground(.hidden)
                            .background(
                                RoundedRectangle(cornerRadius: DS.Radius.small)
                                    .fill(DS.ink.opacity(0.045))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: DS.Radius.small)
                                    .stroke(DS.bronze.opacity(0.25), lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.small))

                        // Voice input button — bottom trailing of the editor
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
                }
                .padding(.horizontal, 4)

                // MARK: - Response Style (full tuning is Pro-only)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Response Style")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(.secondary)
                            .textCase(.uppercase)
                        Spacer()
                        Text(temperatureLabel)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    if subscriptionManager.isPro {
                        Slider(value: $temperature, in: 0.3...1.0, step: 0.1)
                            .tint(DS.bronze)
                    } else {
                        // Free tier: classic style only — tap to upgrade
                        Button(action: { subscriptionManager.openPaywall(.styleTuning) }) {
                            HStack(spacing: 8) {
                                Text(AppState.tr("Classic · Direct"))
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                                Spacer()
                                Image(systemName: "lock.fill")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            .padding(.vertical, 10)
                            .padding(.horizontal, 12)
                            .background(
                                RoundedRectangle(cornerRadius: DS.Radius.small)
                                    .fill(DS.ink.opacity(0.045))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: DS.Radius.small)
                                    .stroke(DS.bronze.opacity(0.25), lineWidth: 1)
                            )
                        }
                        Text(AppState.tr("upgrade_for_styles"))
                            .font(.caption2)
                            .foregroundColor(.secondary.opacity(0.8))
                    }
                }
                .padding(.horizontal, 4)

                // MARK: - Seek Button（朱砂印章）
                SealButton(
                    character: "求",
                    caption: isSeeking ? AppState.tr("seal_seeking") : AppState.tr("seal_seek_caption"),
                    enabled: !question.trimmingCharacters(in: .whitespaces).isEmpty && !isSeeking,
                    busy: isSeeking,
                    action: seekWisdom
                )
                .frame(maxWidth: .infinity)

                // MARK: - Error
                if let error = errorMessage {
                    HStack {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundColor(DS.cinnabar)
                        Text(error)
                            .font(.callout)
                            .foregroundColor(DS.inkSoft)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: DS.Radius.small)
                            .fill(DS.cinnabar.opacity(0.07))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.Radius.small)
                            .stroke(DS.cinnabar.opacity(0.25), lineWidth: 1)
                    )
                }

                // MARK: - Quota exhausted (HTTP 429)
                // 与网络错误分开：额度是「明天恢复 / 升级解锁」，不是「检查网络」。
                if quotaExceeded {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "hourglass")
                                .foregroundColor(DS.bronze)
                            Text(AppState.tr("quota_reached_title"))
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .foregroundColor(DS.ink)
                        }
                        Text(AppState.tr("quota_reached_body"))
                            .font(.caption)
                            .foregroundColor(DS.inkSoft)
                            .fixedSize(horizontal: false, vertical: true)

                        if !subscriptionManager.isPro {
                            Button {
                                // 用 .seekLimitToday（语义=今日额度用完），不是 .seekResult
                                subscriptionManager.openPaywall(.seekLimitToday)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "crown.fill")
                                        .font(.caption)
                                    Text(AppState.tr("quota_reached_cta"))
                                        .font(.caption)
                                        .fontWeight(.semibold)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(DS.bronze.opacity(0.14))
                                .foregroundColor(DS.bronze)
                                .cornerRadius(DS.Radius.small)
                            }
                        }
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: DS.Radius.small)
                            .fill(DS.bronze.opacity(0.07))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.Radius.small)
                            .stroke(DS.bronze.opacity(0.30), lineWidth: 1)
                    )
                }

                // MARK: - Result
                if let result = result {
                    WisdomResultView(result: result, question: question, scenarioType: selectedScenario)
                        .transition(.opacity.combined(with: .scale(scale: 0.97)).combined(with: .move(edge: .bottom)))

                    // Pro 横幅（心流转化位：用户刚收到一次完整的智慧回应，价值感最高的一刻）
                    if !subscriptionManager.isPro {
                        Button(action: { subscriptionManager.openPaywall(.seekResult) }) {
                            HStack(spacing: 10) {
                                Image(systemName: "crown.fill")
                                    .font(.subheadline)
                                    .foregroundColor(DS.cinnabar)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(AppState.tr("seek_banner_title"))
                                        .font(DS.title(16))
                                        .foregroundColor(DS.ink)
                                    Text(AppState.tr("seek_banner_sub"))
                                        .font(.caption)
                                        .foregroundColor(DS.inkSoft)
                                        .multilineTextAlignment(.leading)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundColor(DS.inkFaint)
                            }
                            .padding(14)
                            .background(
                                RoundedRectangle(cornerRadius: DS.Radius.small)
                                    .fill(DS.bronze.opacity(0.10))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: DS.Radius.small)
                                    .stroke(DS.bronze.opacity(0.35), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding()
        }
        // 原来这里有 100pt 透明 safeAreaInset「躲 tab bar」。已删：ScrollView 本身就在
        // tab bar 的安全区内，这层是重复补偿。iPhone Duo 展开后 tab bar 移到右缘，
        // 它会变成底部死白。
        //
        // 展开态限宽：本页主体是「经文卡 + 输入框 + 结果长文」，铺满内屏宽后
        // 结果段落每行 40+ 字，眼睛找不到下一行起点。限到 640 居中；窄屏可用宽
        // 本就不足 640，行为不变。
        // ⚠️ 排在 `.paperBackground()` 之前 —— 纸色靠 ignoresSafeArea 铺满，
        // 若限宽在它外层，两侧会露出 TabView 的白底。
        .readableColumn(max: 640)
        .paperBackground()
        .scrollDismissesKeyboard(.immediately)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { dismissKeyboard() }
                    .fontWeight(.semibold)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: result != nil)
        // .sheet 提到 ContentView 顶层（修 bug 2026-09-02：原此处 + SettingsView 重复 attach
        // 同一 binding，导致 SwiftUI sheet 状态冲突，paywall 第一次 present 瞬间被关掉）。
        .alert(AppState.tr("Microphone access needed"), isPresented: $showSpeechPermissionDenied) {
            Button(AppState.tr("OK"), role: .cancel) {}
        } message: {
            Text(AppState.tr("Allow microphone and speech recognition in Settings to use voice input."))
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    // MARK: - Daily Verse Collapse / Expand

    /// 展开态右上角（topTrailing）的收起入口。
    /// 单独做成按钮而不是给整卡挂手势——避免"点正文 = 内容消失"。
    private var collapseButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.25)) { showDailyVerse = false }
        } label: {
            Image(systemName: "chevron.up")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(DS.inkFaint)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(6)
        .accessibilityLabel(AppState.tr("daily_verse_collapse"))
    }

    /// 收起态：一条可点回来的细横条。
    /// 保留「出自哪一章」信息，让用户知道收起的是哪一段。
    private func collapsedVerseBar(verse: DailyVerse, isPersonalized: Bool) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.25)) { showDailyVerse = true }
        } label: {
            HStack(spacing: 8) {
                Text(AppState.tr(isPersonalized ? "personalized_verse_eyebrow" : "daily_verse_eyebrow"))
                    .eyebrowStyle(isPersonalized ? DS.cinnabar : DS.bronze)

                Spacer(minLength: 8)

                Text(verse.source)
                    .fontWeight(.semibold)
                if !verse.localizedChapter.isEmpty {
                    Text("· \(verse.localizedChapter)")
                }

                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(DS.inkFaint)
            }
            .font(.caption)
            .foregroundColor(DS.inkSoft)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .paperCard(padding: 12)
        .accessibilityLabel(AppState.tr("daily_verse_expand"))
    }

    // MARK: - Voice Input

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

    private func toggleRecording() {
        if speechService.isRecording {
            let transcript = speechService.stopRecording()
            let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if question.isEmpty {
                    question = trimmed
                } else {
                    question += " " + trimmed
                }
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

    // MARK: - Actions

    private func seekWisdom() {
        guard !question.trimmingCharacters(in: .whitespaces).isEmpty else { return }

        // Check daily usage limit for free tier
        guard appState.canSeekWisdom else {
            subscriptionManager.openPaywall(.seekLimitToday)
            return
        }

        isSeeking = true
        errorMessage = nil
        quotaExceeded = false
        result = nil

        let apiQuestion = question
        let apiScenario = selectedScenario.apiValue
        // Free tier is locked to the classic (direct) style
        let apiTemperature = subscriptionManager.isPro ? temperature : 0.4

        Task {
            do {
                let client = APIClient()
                let response = try await client.seekWisdom(
                    question: apiQuestion,
                    scenarioType: apiScenario,
                    temperature: apiTemperature,
                    language: appState.language.rawValue,
                    authToken: AuthService.shared.token
                )

                await MainActor.run {
                    result = response
                    isSeeking = false
                    appState.incrementDailyUsage()
                    Analytics.track("seek_completed", ["pro": subscriptionManager.isPro ? "1" : "0"])

                    // 第 2 次求取成功弹评分：用户刚拿到价值 → 此时转化率最高
                    ReviewPromptService.shared.promptAfterSeek(totalSeeks: appState.totalSeekCount)

                    // Auto-save to journal
                    saveToJournal(response: response)
                }
            } catch let error as APIError {
                await MainActor.run {
                    isSeeking = false
                    switch error {
                    case .quotaExceeded:
                        // 免费额度 3 次/天用完 → 引导升级，而不是让用户去查网络
                        quotaExceeded = true
                        errorMessage = nil
                    default:
                        errorMessage = AppState.tr("The sage is silent. Check your connection and try again.")
                    }
                }
            } catch {
                await MainActor.run {
                    errorMessage = AppState.tr("The sage is silent. Check your connection and try again.")
                    isSeeking = false
                }
            }
        }
    }

    /// Free tier journal entry cap (Pro is unlimited)
    static let freeJournalLimit = 20

    /// 经藏邀请终身只弹一次
    private static let libraryInviteShownKey = "library.invite.shown"

    private func saveToJournal(response: WisdomResponse) {
        Task {
            do {
                // Free tier: cap journal at freeJournalLimit entries — prompt upgrade when full
                if !subscriptionManager.isPro {
                    let existing = try await api.listJournal(limit: 50)
                    if existing.count >= Self.freeJournalLimit {
                        await MainActor.run {
                            subscriptionManager.openPaywall(.journalFull)
                        }
                        print("[Journal] Free tier limit reached (\(Self.freeJournalLimit)) — entry not saved")
                        return
                    }
                }

                let client = APIClient()
                _ = try await client.saveJournal(
                    question: question,
                    scenarioType: selectedScenario.apiValue,
                    passage: response.passage,
                    wisdom: response.wisdom,
                    reflection: response.reflection,
                    wayForward: response.way_forward
                )

                // 保存成功后引导进经藏（增值型邀请，不是付费墙）：用户刚把一次洞见存下来，
                // 此刻是「想更系统地学」的意愿峰值。仅非 Pro、且终身只弹一次 ——
                // 每次 seek 都弹会变成骚扰，反而压低留存。
                // 时序上与评分弹窗天然错开：首次 seek 走这里，第 2 次 seek 才触发评分。
                await MainActor.run {
                    guard !subscriptionManager.isPro,
                          !UserDefaults.standard.bool(forKey: Self.libraryInviteShownKey) else { return }
                    UserDefaults.standard.set(true, forKey: Self.libraryInviteShownKey)
                    appState.showingLibraryInvite = true
                }
            } catch {
                // Silent fail — journal save is non-critical
                print("Failed to save journal: \(error)")
            }
        }
    }

    private var temperatureLabel: String {
        switch temperature {
        case ..<0.5: return AppState.tr("Classic · Direct")
        case ..<0.8: return AppState.tr("Balanced")
        default: return AppState.tr("Reflective · Poetic")
        }
    }

    private var usageText: String {
        if appState.seeksRemainingToday == Int.max {
            return AppState.tr("Unlimited free today")
        }
        return String(format: AppState.tr("free_today_fmt"), appState.seeksRemainingToday)
    }
}

// MARK: - Scenario Chip

struct ScenarioChip: View {
    let scenario: ScenarioType
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: scenario.icon)
                    .font(.caption)
                Text(AppState.tr(scenario.rawValue))
                    .font(.subheadline)
                    .fontWeight(isSelected ? .semibold : .regular)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.small)
                    .fill(isSelected ? DS.ink : DS.paperHi)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.small)
                    .stroke(isSelected ? Color.clear : DS.bronze.opacity(0.30), lineWidth: 1)
            )
            .foregroundColor(isSelected ? DS.paperHi : DS.ink)
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.small))
        }
    }
}
