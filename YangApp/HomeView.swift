import SwiftUI
import UIKit
import CoreLocation

/// Native home screen: capsule + reminder on top, swipeable
/// glass card, tools below — every tool opens a native page.
/// No permanent card label strip: the card name appears briefly
/// under the card while swiping, then hides again.
struct HomeView: View {
    @ObservedObject var store: HomeStore
    var onOpenRemote: () -> Void
    var onOpenCloud: (CloudTab) -> Void
    var onOpenHonor: () -> Void
    var onOpenAccounting: () -> Void
    var onOpenSettings: () -> Void

    @State private var currentCard = 0
    /// Ongoing tasks feed the top-left live capsule directly
    /// (no separate floating capsule on home).
    @ObservedObject private var ongoing = OngoingStore.shared
    /// Fractional page position of the custom pager below
    /// (integer at rest). The pager is hand-rolled on purpose:
    /// `TabView`'s page container clipped the glass card's
    /// shadow/backdrop into a flat gray rectangle under the
    /// card, and no padding or `scrollClipDisabled` on the
    /// TabView reaches its internal scroll view to stop that.
    @State private var pagePosition: CGFloat = 0
    @State private var dragStartPosition: CGFloat?
    @State private var dragLockTranslation: CGSize?
    /// nil = axis not decided yet, true = horizontal paging,
    /// false = vertical (let the page scroll, ignore the drag).
    @State private var dragIsHorizontal: Bool?
    @State private var isPaging = false
    /// Transient card name shown under the card while swiping.
    /// Card a widget tap asked for; weather may not exist
    /// until location data lands, so keep it pending and retry.
    @State private var pendingCard: String?
    @State private var pendingCardAt = Date.distantPast
    /// Morph identity: header capsules blend in their container.
    @State private var browserURL: BrowserURL?
    @State private var expandedCard: Card?
    @State private var districtText = ""
    @State private var powerAction: String?
    @State private var powerMessage = ""
    @Namespace private var headerGlass
    /// Day/night preference (自动/浅色/深色), cycled by the
    /// header theme button; ContentView applies it app-wide.
    /// There is deliberately no matching row in settings.
    @AppStorage(YangThemeMode.storageKey)
    private var themeModeRaw = YangThemeMode.auto.rawValue

    private var themeMode: YangThemeMode {
        YangThemeMode(rawValue: themeModeRaw) ?? .auto
    }

    private enum Card: String, CaseIterable, Identifiable {
        var id: String { rawValue }
        case greeting, notifications, android, server
        var label: String {
            switch self {
            case .greeting: return "时间天气"
            case .notifications: return "通知"
            case .android: return "安卓备用机"
            case .server: return "服务器"
            }
        }
    }

    private var cards: [Card] {
        // Order + visibility from 后台 → 首页设置.
        let ordered = store.cardsOrder.compactMap {
            Card(rawValue: $0) }
            + Card.allCases.filter {
                !store.cardsOrder.contains($0.rawValue) }
        let visible = ordered.filter { card in
            switch card {
            case .greeting:
                return store.cardEnabled("greeting")
            case .notifications:
                return store.cardEnabled("notifications")
            case .android:
                return store.cardEnabled("android")
            case .server:
                return store.cardEnabled("server")
            }
        }
        // Never an empty pager (all off).
        return visible.isEmpty ? [.greeting] : visible
    }

    private var selectedCard: Card {
        cards[min(currentCard, max(cards.count - 1, 0))]
    }

    /// Card nearest the fractional pager position — the
    /// live capsule follows this while swiping.
    private var nearestCard: Card {
        let index = min(max(Int(pagePosition.rounded()), 0),
                        max(cards.count - 1, 0))
        return cards[index]
    }

    var body: some View {
        ScrollView {
            VStack(spacing: YangLayout.gap) {
                header
                cardPager
                if store.androidPaired == false {
                    pairingRow
                }
                tools
            }
            .padding(.horizontal, YangLayout.margin)
            .padding(.top, 4)
            .padding(.bottom, 32)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .inAppBrowser($browserURL)
        .sheet(item: $expandedCard) { card in expandedSheet(card) }
        .alert(powerAction == "restart" ? "重启服务器？" : "关机服务器？",
                            isPresented: Binding(get: { powerAction != nil },
                                                 set: { if !$0 { powerAction = nil } })) {
            Button(powerAction == "restart" ? "重启" : "关机", role: .destructive) {
                if let action = powerAction { Task { await runPower(action) } }
            }
            Button("取消", role: .cancel) { powerAction = nil }
        } message: { Text("60 秒后执行，期间服务会中断。") }
        .alert("服务器", isPresented: Binding(get: { !powerMessage.isEmpty },
                                              set: { if !$0 { powerMessage = "" } })) {
            Button("好", role: .cancel) {}
        } message: { Text(powerMessage) }
        // A horizontal card swipe must not also scroll the page.
        .scrollDisabled(isPaging)
        .refreshable { store.refreshAll() }
        .onAppear { store.start() }
        .onDisappear {
            // Never leave the page scroll locked or the label
            // up if a swipe is interrupted by navigation.
            isPaging = false
            dragIsHorizontal = nil
        }
        .onChange(of: cards.count) { count in
            if currentCard >= count { currentCard = max(count - 1, 0) }
            if !isPaging {
                pagePosition = CGFloat(currentCard)
            }
            applyPendingCard()
        }
        .onChange(of: currentCard) { index in
            haptic()
            // While swiping the drag owns pagePosition; only
            // programmatic changes (widget tap) animate it here.
            guard !isPaging else { return }
            withAnimation(YangMotion.spring) {
                pagePosition = CGFloat(index)
            }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: .yangHomeCard)) { note in
            pendingCard = note.object as? String
            pendingCardAt = Date()
            applyPendingCard()
        }
    }

    private func applyPendingCard() {
        // A card that never appears (permission denied, card
        // disabled) must not hijack the pager hours later
        // when it finally does.
        if Date().timeIntervalSince(pendingCardAt) > 30 {
            pendingCard = nil
            return
        }
        guard let pendingCard else { return }
        if pendingCard == "notifications" {
            self.pendingCard = nil
            expandedCard = .notifications
            return
        }
        guard let index = cards.firstIndex(where: {
                  $0.rawValue == (pendingCard == "weather" || pendingCard == "sunset"
                      ? "greeting" : pendingCard)
              }) else { return }
        currentCard = index
        self.pendingCard = nil
    }

    /// Only while unpaired: one quiet row, same width and
    /// radius language as the tool tiles below it.
    private var pairingRow: some View {
        Button(action: onOpenRemote) {
            HStack(spacing: 12) {
                Image(systemName: "iphone.gen3.radiowaves.left.and.right")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(YangTheme.accent)
                Text("安卓未配对")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(YangTheme.text)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(YangTheme.secondary)
            }
            .padding(.horizontal, YangLayout.cardHorizontal)
            .padding(.vertical, 14)
            .glassCard(radius: YangLayout.radiusCard,
                       interactive: true)
            .contentShape(RoundedRectangle(
                cornerRadius: YangLayout.radiusCard))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Header

    /// Top-left live capsule = the one real-time surface:
    /// ongoing task status/progress first, then transient
    /// notices, then the card being swiped to (nearest page,
    /// so it syncs during the swipe, not after it lands).
    private var capsuleText: String {
        if let task = ongoing.top {
            var text = task.title
            if !task.detail.isEmpty { text += " · " + task.detail }
            if let progress = task.progress {
                text += " \(Int((progress * 100).rounded()))%"
            }
            if ongoing.tasks.count > 1 {
                text += " +\(ongoing.tasks.count - 1)"
            }
            return text
        }
        if let transient = store.transient { return transient }
        switch nearestCard {
        case .greeting:
            let parts = [Self.greeting(), store.place,
                         store.weather?.word ?? "",
                         store.weather.map { "\(Int($0.temp.rounded()))°" }
                            ?? ""].filter { !$0.isEmpty }
            return parts.joined(separator: " · ")
        case .notifications:
            return "通知记录"
        case .android:
            guard let a = store.android, a.online == true else {
                return "安卓离线"
            }
            return "安卓在线 · 电量 \(a.battery.map(String.init) ?? "--")% · \(a.networkText)"
        case .server:
            return store.reminders.first { $0.scene == "server" }?.text
                ?? (store.serverOnline == nil ? "服务器"
                    : store.serverOnline == true
                        ? "服务器在线" : "服务器离线")
        }
    }

    private var header: some View {
        YangGlassContainer(spacing: 16) {
            HStack(spacing: 10) {
                HStack(spacing: 10) {
                    Image("YangLogo")
                        .resizable()
                        .scaledToFill()
                        .frame(width: 28, height: 28)
                        .clipShape(Circle())
                    if ongoing.top != nil {
                        Circle()
                            .fill(YangTheme.accent)
                            .frame(width: 8, height: 8)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(capsuleText)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(YangTheme.text)
                            .lineLimit(1)
                            .contentTransition(.opacity)
                        if let progress = ongoing.top?.progress {
                            ProgressView(value: min(max(progress, 0), 1))
                                .progressViewStyle(.linear)
                                .tint(YangTheme.accent)
                                .frame(width: 120)
                        }
                    }
                }
                .padding(.leading, 5)
                .padding(.trailing, 15)
                .padding(.vertical, 5)
                .glassCapsule()
                .contentShape(Capsule())
                .onTapGesture {
                    if let task = ongoing.top {
                        if task.route == "drive" {
                            onOpenCloud(.files)
                        } else if task.route == "album" {
                            onOpenCloud(.album)
                        }
                        else { onOpenRemote() }
                    } else if nearestCard == .notifications {
                        expandedCard = .notifications
                    }
                }
                .yangGlassID("headerCapsule", in: headerGlass)
                .animation(YangMotion.spring,
                           value: capsuleText)

                Spacer(minLength: 0)

                HStack(spacing: 2) {
                    // Day/night: tap cycles 自动 → 浅色 → 深色.
                    headerButton(themeMode.symbol) {
                        themeModeRaw = themeMode.next.rawValue
                        haptic()
                    }
                    .accessibilityLabel("主题：\(themeMode.label)")
                    headerButton(store.notificationsOn
                                 ? "bell.fill" : "bell.slash") {
                        store.toggleNotifications()
                    }
                    .accessibilityLabel(store.notificationsOn
                        ? "通知接收：开" : "通知接收：关")
                    // Gear opens the one-page settings.
                    headerButton("gearshape") { onOpenSettings() }
                        .accessibilityLabel("设置")
                }
                .padding(.horizontal, 3)
                .glassCapsule()
                .yangGlassID("headerActions", in: headerGlass)
        }
        }
    }

    private func headerButton(_ symbol: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(YangTheme.text)
                .frame(width: 38, height: 38)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Cards

    /// Hand-rolled full-bleed pager: cards are flat fills with
    /// no shadow to clip. Negative horizontal padding cancels
    /// the page margin so the neighbouring card rests fully
    /// off-screen; the margin inset inside each page keeps the
    /// card itself aligned with the rest of the column. The
    /// transient card name overlays the card's bottom edge, so
    /// showing it never pushes the tools below (1.5 jumped).
    private var cardPager: some View {
        GeometryReader { geo in
            ZStack {
                ForEach(Array(cards.enumerated()),
                        id: \.element) { index, card in
                    if abs(CGFloat(index) - pagePosition) < 1.01 {
                        cardView(card)
                            .padding(.horizontal, YangLayout.margin)
                            .frame(width: geo.size.width, height: 200)
                            .offset(x: (CGFloat(index) - pagePosition)
                                    * geo.size.width)
                    }
                }
            }
            .frame(width: geo.size.width, height: 200)
            .clipped()
            .contentShape(Rectangle())
            .simultaneousGesture(pagerDrag(width: geo.size.width))
        }
        .frame(height: 200)
        .padding(.horizontal, -YangLayout.margin)
    }

    private func pagerDrag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                if dragIsHorizontal == nil {
                    let horizontal = abs(value.translation.width)
                        > abs(value.translation.height)
                    dragIsHorizontal = horizontal
                    guard horizontal else { return }
                    dragStartPosition = pagePosition
                    dragLockTranslation = value.translation
                    isPaging = true
                }
                guard dragIsHorizontal == true,
                      let start = dragStartPosition,
                      let lock = dragLockTranslation,
                      width > 0 else { return }
                let delta = value.translation.width - lock.width
                pagePosition = rubberBanded(start - delta / width)
                let nearest = min(max(Int(pagePosition.rounded()), 0),
                                  max(cards.count - 1, 0))
                if nearest != currentCard { currentCard = nearest }
            }
            .onEnded { value in
                defer {
                    dragIsHorizontal = nil
                    dragStartPosition = nil
                    dragLockTranslation = nil
                }
                guard dragIsHorizontal == true,
                      let start = dragStartPosition, width > 0
                else { return }
                // Land where the flick was heading, not just
                // where the finger lifted.
                let predicted = start
                    - value.predictedEndTranslation.width / width
                let target = min(max(Int(predicted.rounded()), 0),
                                 max(cards.count - 1, 0))
                withAnimation(YangMotion.spring) {
                    pagePosition = CGFloat(target)
                }
                if target != currentCard { currentCard = target }
                isPaging = false
            }
    }

    /// Resistance past the first/last card instead of a hard stop.
    private func rubberBanded(_ position: CGFloat) -> CGFloat {
        let last = CGFloat(max(cards.count - 1, 0))
        if position < 0 { return position * 0.35 }
        if position > last { return last + (position - last) * 0.35 }
        return position
    }

    @ViewBuilder
    private func cardView(_ card: Card) -> some View {
        Group {
        switch card {
        case .greeting: greetingCard
        case .notifications: notificationsCard
        case .android: androidCard
        case .server: serverCard
        }
        }
        .contentShape(RoundedRectangle(cornerRadius: YangLayout.radiusHero))
        .onTapGesture {
            // Every card opens as a bottom sheet (half, then
            // swipe up for full) — notifications included,
            // no separate page jump.
            haptic(); expandedCard = card
            if card == .greeting { loadDistrict() }
        }
    }

    private func cardShell<Content: View>(
        interactive: Bool = false,
        @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: .topLeading)
            .glassCard(radius: YangLayout.radiusHero, interactive: interactive)
    }

    private var greetingCard: some View {
        cardShell(interactive: true) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let now = context.date
                VStack(alignment: .leading, spacing: 6) {
                    Text(Self.greeting(now))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(YangTheme.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(Self.timeText(now))
                            .font(.system(size: 52, weight: .semibold,
                                          design: .rounded))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Text(Self.secondsText(now))
                            .font(.headline.weight(.medium))
                            .foregroundStyle(YangTheme.secondary)
                            .monospacedDigit()
                    }
                    .foregroundStyle(YangTheme.text)
                    HStack(alignment: .center, spacing: 12) {
                        Text(Self.dateText(now))
                            .font(.footnote)
                            .foregroundStyle(YangTheme.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if let weather = store.weather {
                            Image(systemName: weather.symbol)
                                .font(.system(size: 30))
                                .symbolRenderingMode(.multicolor)
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("\(Int(weather.temp.rounded()))° \(weather.word)")
                                    .font(.headline)
                                    .foregroundStyle(YangTheme.text)
                                    .lineLimit(1)
                                Text(store.place)
                                    .font(.footnote)
                                    .foregroundStyle(YangTheme.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    Spacer()
                    dayProgress(now)
                }
            }
        }
    }

    private func dayProgress(_ now: Date) -> some View {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: now)
        // DST days are not 86400s; clamp so the bar cannot
        // overshoot its track.
        let progress = min(1, max(0,
            now.timeIntervalSince(start) / 86400))
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(YangTheme.secondary.opacity(0.25))
                Capsule().fill(YangTheme.accent)
                    .frame(width: max(10, geo.size.width * progress))
            }
        }
        .frame(height: 4)
    }

    private var notificationsCard: some View {
        cardShell(interactive: true) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("通知")
                        .font(.system(size: 16, weight: .semibold))
                    Spacer()
                    Image(systemName: "chevron.up")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(YangTheme.secondary)
                }
                .foregroundStyle(YangTheme.text)
                if store.history.isEmpty {
                    Spacer()
                    Text(store.historyFailed ? "读取失败" : "暂无通知")
                        .foregroundStyle(YangTheme.secondary)
                    Spacer()
                } else {
                    ForEach(store.history.prefix(3)) { item in
                        NotifyRow(item: item, compact: true)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    /// 备用机卡: 屏幕 / 电池 / 网络 at a glance, tap for
    /// detail + remote control entry (2026-12-18).
    private var androidCard: some View {
        cardShell(interactive: true) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(store.android?.online == true
                              ? YangTheme.accent : Color.red)
                        .frame(width: 9, height: 9)
                    Text(store.android?.online == true
                         ? "安卓在线" : "安卓离线")
                        .font(.headline)
                        .foregroundStyle(YangTheme.text)
                    Spacer()
                    Text(store.android?.model ?? "备用机")
                        .font(.caption)
                        .foregroundStyle(YangTheme.secondary)
                        .lineLimit(1)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: store.android?.charging == true
                          ? "battery.100.bolt" : "battery.75")
                        .foregroundStyle(YangTheme.accent)
                    Text(store.android?.battery.map { "\($0)%" }
                         ?? "--%")
                        .font(.system(size: 40, weight: .semibold,
                                      design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(YangTheme.text)
                    Text(store.android?.charging == true
                         ? "充电中" : "电池")
                        .font(.footnote)
                        .foregroundStyle(YangTheme.secondary)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 3) {
                        Label(store.android?.screenOn == true
                              ? (store.android?.locked == true
                                 ? "亮屏锁定" : "亮屏使用中")
                              : "息屏",
                              systemImage: "iphone")
                        Label(store.android?.networkText ?? "网络未知",
                              systemImage: store.android?.network
                                  == "wifi" ? "wifi"
                                  : "antenna.radiowaves.left.and.right")
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(YangTheme.text)
                }
                metric("电量", store.android?.battery.map(Double.init))
                Spacer(minLength: 0)
                Text(store.android?.online == true
                     ? "↓ \(Self.rateText(store.android?.rxBps)) · ↑ \(Self.rateText(store.android?.txBps)) · 点开控制安卓"
                     : "超过 3 分钟未上报，点开查看")
                    .font(.caption)
                    .foregroundStyle(YangTheme.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var serverCard: some View {
        cardShell(interactive: true) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(store.serverOnline == nil
                              ? YangTheme.secondary.opacity(0.5)
                              : store.serverOnline == true
                                  ? YangTheme.accent : Color.red)
                        .frame(width: 9, height: 9)
                    Text(store.serverOnline == nil ? "服务器检测中"
                         : store.serverOnline == true
                             ? "服务器在线" : "服务器离线")
                        .font(.headline)
                        .foregroundStyle(YangTheme.text)
                    Spacer()
                    Text(Self.uptimeText(store.server?.uptimeSeconds))
                        .font(.caption)
                        .foregroundStyle(YangTheme.secondary)
                }
                metric("CPU", store.server?.cpuPercent)
                metric("内存", store.server?.memoryUsedPercent)
                metric("磁盘", store.server?.diskUsedPercent)
                Spacer(minLength: 0)
                Text(networkText)
                    .font(.caption)
                    .foregroundStyle(YangTheme.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
    }

    private func metric(_ name: String, _ percent: Double?) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(name)
                    .font(.caption)
                    .foregroundStyle(YangTheme.secondary)
                Spacer()
                Text(percent.map { "\(Int($0.rounded()))%" } ?? "--")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(YangTheme.text)
                    .monospacedDigit()
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(YangTheme.secondary.opacity(0.22))
                    Capsule().fill(YangTheme.accent)
                        .frame(width: geo.size.width
                               * min(1, max(0, (percent ?? 0) / 100)))
                }
            }
            .frame(height: 4)
            .animation(YangMotion.page, value: percent)
        }
    }

    private var networkText: String {
        guard let interfaces = store.network?.interfaces,
              !interfaces.isEmpty else { return "" }
        let rx = interfaces.values.reduce(0) { $0 + ($1.rxBytes ?? 0) }
        let tx = interfaces.values.reduce(0) { $0 + ($1.txBytes ?? 0) }
        var text = (store.network?.online == true ? "网络正常" : "网络异常")
            + " · ↓ \(Self.rateText(store.network?.rxBps)) · ↑ \(Self.rateText(store.network?.txBps))"
        if let load = store.server?.load1 {
            text += " · 负载 \(String(format: "%.2f", load))"
        }
        return text
    }


    // MARK: - Expanded cards

    private func loadDistrict() {
        guard let coordinate = store.coordinate else { return }
        CLGeocoder().reverseGeocodeLocation(
            CLLocation(latitude: coordinate.latitude,
                       longitude: coordinate.longitude)) { placemarks, _ in
            let mark = placemarks?.first
            let parts = [mark?.administrativeArea, mark?.locality,
                         mark?.subLocality, mark?.thoroughfare]
                .compactMap { $0 }.filter { !$0.isEmpty }
            DispatchQueue.main.async {
                districtText = parts.joined(separator: " · ")
            }
        }
    }

    private func runPower(_ action: String) async {
        powerAction = nil
        guard await FaceAuth.authenticate(
            reason: action == "restart" ? "重启服务器" : "关机服务器")
        else { powerMessage = "Face ID 验证未通过"; return }
        do {
            _ = try await YangAPI.json("/api/server/power", method: "POST",
                body: ["action": action, "confirm": true], authorized: true)
            powerMessage = action == "restart"
                ? "已安排重启，60 秒后执行" : "已安排关机，60 秒后执行"
        } catch { powerMessage = YangAPI.friendly(error) }
    }

    @ViewBuilder
    private func expandedSheet(_ card: Card) -> some View {
        if card == .notifications {
            // Bottom half-sheet first; swipe up expands to
            // full screen (large detent), swipe down closes.
            NotificationsView(
                store: store, embedded: true,
                onBack: { expandedCard = nil },
                onOpenRemote: {
                    expandedCard = nil
                    onOpenRemote()
                })
            .background(YangBackground())
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        } else {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(card.label).font(.title2.weight(.semibold))
                    Spacer()
                    Button { expandedCard = nil } label: {
                        Image(systemName: "xmark")
                            .frame(width: 36, height: 36).glassCapsule()
                    }.buttonStyle(.plain)
                }.foregroundStyle(YangTheme.text)
                switch card {
                case .greeting:
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(Self.greeting(context.date))
                                .foregroundStyle(YangTheme.secondary)
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(Self.timeText(context.date))
                                    .font(.system(size: 64, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                Text(Self.secondsText(context.date))
                                    .font(.title3).foregroundStyle(YangTheme.secondary)
                            }.foregroundStyle(YangTheme.text)
                            Text(Self.dateText(context.date))
                                .foregroundStyle(YangTheme.secondary)
                            dayProgress(context.date)
                        }
                    }
                    HStack(spacing: 14) {
                        Image(systemName: store.weather?.symbol ?? "cloud.fill")
                            .font(.system(size: 44)).symbolRenderingMode(.multicolor)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(store.weather.map { "\(Int($0.temp.rounded()))° \($0.word)" } ?? "天气暂无")
                                .font(.title3.weight(.semibold))
                            Text(districtText.isEmpty ? store.place : districtText)
                                .font(.subheadline).foregroundStyle(YangTheme.secondary)
                        }
                    }.foregroundStyle(YangTheme.text)
                        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                        .glassCard(radius: YangLayout.radiusCard)
                    if let times = store.sunTimes {
                        detailRow("sunrise.fill", "日出", Self.timeText(times.sunrise))
                        detailRow("sunset.fill", "日落", Self.timeText(times.sunset))
                    }
                case .server:
                    detailRow("server.rack", store.serverOnline == true ? "服务器在线" : "服务器离线",
                              Self.uptimeText(store.server?.uptimeSeconds))
                    metric("CPU", store.server?.cpuPercent)
                    metric("内存", store.server?.memoryUsedPercent)
                    metric("磁盘", store.server?.diskUsedPercent)
                    detailRow("arrow.down.circle.fill", "下载速率",
                              Self.rateText(store.network?.rxBps))
                    detailRow("arrow.up.circle.fill", "上传速率",
                              Self.rateText(store.network?.txBps))
                    detailRow("gauge.with.dots.needle.33percent", "负载",
                              store.server?.load1.map { String(format: "%.2f", $0) } ?? "--")
                    HStack(spacing: 12) {
                        powerButton("重启", "arrow.clockwise", "restart")
                        powerButton("关机", "power", "shutdown")
                    }
                case .android:
                    detailRow("smartphone",
                              store.android?.online == true
                                  ? "安卓在线" : "安卓离线",
                              store.android?.model ?? "备用机")
                    detailRow("battery.75", "电池",
                              (store.android?.battery.map {
                                  "\($0)%" } ?? "--")
                              + (store.android?.charging == true
                                 ? " · 充电中" : ""))
                    detailRow("iphone", "屏幕",
                              store.android?.screenOn == true
                                  ? (store.android?.locked == true
                                     ? "亮屏锁定" : "亮屏使用中")
                                  : "息屏")
                    detailRow("wifi", "网络",
                              store.android?.networkText ?? "未知")
                    detailRow("arrow.down.circle.fill", "下载速率",
                              Self.rateText(store.android?.rxBps))
                    detailRow("arrow.up.circle.fill", "上传速率",
                              Self.rateText(store.android?.txBps))
                    Button {
                        expandedCard = nil
                        onOpenRemote()
                    } label: {
                        Label("控制安卓", systemImage: "display")
                            .font(.headline)
                            .foregroundStyle(YangTheme.accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .glassCard(
                                radius: YangLayout.radiusCard,
                                interactive: true)
                    }
                    .buttonStyle(.plain)
                case .notifications:
                    EmptyView()
                }
            }
            .padding(22)
        }
        .background(YangBackground())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        }
    }

    private func detailRow(_ symbol: String, _ title: String,
                           _ value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(YangTheme.accent)
                .frame(width: 24)
            Text(title).foregroundStyle(YangTheme.text)
            Spacer()
            Text(value).foregroundStyle(YangTheme.secondary)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .glassCard(radius: YangLayout.radiusCard)
    }

    private func powerButton(_ title: String, _ symbol: String,
                             _ action: String) -> some View {
        Button { powerAction = action } label: {
            Label(title, systemImage: symbol)
                .font(.headline).foregroundStyle(.red)
                .frame(maxWidth: .infinity).padding(.vertical, 14)
                .glassCard(radius: YangLayout.radiusCard, interactive: true)
        }.buttonStyle(.plain)
    }

    static func rateText(_ bps: Double?) -> String {
        guard let bps else { return "--" }
        return bytesText(bps) + "/s"
    }

    // MARK: - Tools

    /// Built-in native tools plus admin-added external pages,
    /// ordered and filtered by the backend settings (tools_order /
    /// hidden_tools / custom_tools). External pages open in the
    /// in-app browser, never jumping to Safari;
    /// everything built in stays native.
    private struct HomeTool: Identifiable {
        var name: String
        var symbol: String
        var path: String
        var description: String? = nil
        var action: () -> Void
        var id: String { path }
    }

    private var homeTools: [HomeTool] {
        var tools = [
            HomeTool(name: "云空间",
                     symbol: "icloud.fill",
                     path: "/tools/cloud/",
                     action: { onOpenCloud(
                         CloudTab(rawValue: UserDefaults.standard
                             .string(forKey: "yang-cloud-tab")
                             ?? "") ?? .album) }),
            HomeTool(name: "远程控制",
                     symbol: "display",
                     path: "/tools/remote/", action: onOpenRemote),
            HomeTool(name: "荣耀",
                     symbol: "storefront.fill",
                     path: "/tools/honor/", action: onOpenHonor),
            HomeTool(name: "记账",
                     symbol: "yensign.circle.fill",
                     path: "/tools/accounting/",
                     action: onOpenAccounting),
        ]
        for custom in store.customTools {
            tools.append(HomeTool(
                name: custom.name,
                symbol: "safari",
                path: custom.path,
                description: custom.description,
                action: {
                    if let url = Self.customURL(custom.path) {
                        browserURL = BrowserURL(url: url)
                    }
                }))
        }
        let order = store.toolsOrder
        return tools
            .filter { !store.hiddenTools.contains($0.path) }
            .sorted { a, b in
                (order.firstIndex(of: a.path) ?? 999)
                    < (order.firstIndex(of: b.path) ?? 999)
            }
    }

    /// Custom nav address: full URL as-is, bare domain
    /// gets https, "/path" resolves against the server.
    static func customURL(_ raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("/") {
            return URL(string: text, relativeTo: HomeStore.base)?
                .absoluteURL
        }
        if text.contains("://") { return URL(string: text) }
        return URL(string: "https://" + text)
    }

    /// Nav tiles per row from 后台 → 首页设置 (2–4).
    /// Built-ins stay icon+name; a custom page also
    /// shows the 介绍 written for it in 首页设置.
    private var tools: some View {
        YangGlassContainer(spacing: 12) {
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: 12),
                    count: min(4, max(2, store.navColumns))),
                spacing: 12) {
                ForEach(homeTools) { tool in
                    toolTile(tool.name, symbol: tool.symbol,
                             description: tool.description,
                             action: tool.action)
                }
            }
        }
        .padding(.top, 4)
    }

    private func toolTile(_ name: String, symbol: String,
                          description: String? = nil,
                          action: @escaping () -> Void) -> some View {
        Button {
            haptic()
            action()
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(YangTheme.accent)
                Spacer(minLength: 0)
                Text(name)
                    .font(.headline)
                    .foregroundStyle(YangTheme.text)
                    .lineLimit(1)
                if let description,
                   !description.isEmpty {
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(YangTheme.secondary)
                        .lineLimit(2)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity,
                   minHeight: store.navColumns >= 3 ? 84 : 96,
                   alignment: .topLeading)
            .glassCard(radius: YangLayout.radiusCard, interactive: true)
            .contentShape(RoundedRectangle(cornerRadius: YangLayout.radiusCard))
        }
        .buttonStyle(.plain)
    }

    private func haptic() {
        guard UserDefaults.standard.object(forKey: "yang-haptics")
                as? Bool ?? true else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    // MARK: - Formatting (mirrors the web homepage)

    static func greeting(_ now: Date = Date()) -> String {
        switch Calendar.current.component(.hour, from: now) {
        case ..<6: return "夜深了"
        case ..<9: return "早上好"
        case ..<12: return "上午好"
        case ..<14: return "中午好"
        case ..<18: return "下午好"
        case ..<23: return "晚上好"
        default: return "夜深了"
        }
    }

    static func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    static func secondsText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "ss"
        return formatter.string(from: date)
    }

    static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter.string(from: date)
    }

    static func uptimeText(_ seconds: Int?) -> String {
        guard let seconds else { return "" }
        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        let minutes = (seconds % 3600) / 60
        if days > 0 { return "已运行 \(days) 天 \(hours) 小时" }
        if hours > 0 { return "已运行 \(hours) 小时 \(minutes) 分" }
        return "已运行 \(minutes) 分钟"
    }

    static func bytesText(_ bytes: Double) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = bytes
        var unit = 0
        while value >= 1024, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        return value >= 100
            ? "\(Int(value.rounded())) \(units[unit])"
            : String(format: "%.1f %@", value, units[unit])
    }
}

/// One notification record: avatar/icon, app + message, time.
struct NotifyRow: View {
    let item: HomeStore.NotifyItem
    var showDate = false
    /// Card-sized row: smaller avatar, one-line message.
    var compact = false

    var body: some View {
        HStack(spacing: 12) {
            avatar
            VStack(alignment: .leading, spacing: 2) {
                Text(item.app)
                    .font(compact ? .footnote.weight(.semibold)
                          : .subheadline.weight(.semibold))
                    .foregroundStyle(YangTheme.text)
                    .lineLimit(1)
                Text(item.message)
                    .font(compact ? .footnote : .subheadline)
                    .foregroundStyle(YangTheme.secondary)
                    .lineLimit(compact ? 1 : 2)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                Text(timeText)
                    .font(.caption)
                    .foregroundStyle(YangTheme.secondary)
                    .monospacedDigit()
                if item.long == true {
                    Circle()
                        .fill(YangTheme.accent)
                        .frame(width: 6, height: 6)
                        .accessibilityLabel("长提醒")
                }
            }
        }
        .padding(.vertical, compact ? 2 : 4)
    }

    private var avatar: some View {
        Group {
            if let url = item.imageURL {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        fallback
                    }
                }
            } else {
                fallback
            }
        }
        .frame(width: compact ? 36 : 42, height: compact ? 36 : 42)
        .clipShape(RoundedRectangle(cornerRadius: compact ? 10 : 12,
                                    style: .continuous))
    }

    private var fallback: some View {
        ZStack {
            YangTheme.aurora
            Text(String(item.app.prefix(1)))
                .font(compact ? .subheadline.weight(.semibold)
                      : .headline)
                .foregroundStyle(YangTheme.text)
        }
    }

    private var timeText: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = showDate
            || !Calendar.current.isDateInToday(item.date)
            ? "M/d HH:mm" : "HH:mm"
        return formatter.string(from: item.date)
    }
}

/// Full notification history. Simple grouped categories,
/// swipe left/right anywhere on the list to switch category,
/// Bark/YANG choice + Android pairing status at the top so
/// notification setup lives where notifications are read.
struct NotificationsView: View {
    @ObservedObject var store: HomeStore
    /// In the home bottom sheet: title + close instead of
    /// the page back header.
    var embedded = false
    var onBack: () -> Void
    var onOpenRemote: () -> Void = {}
    @State private var confirmClear = false
    @State private var filter = "all"

    /// Few, grouped options instead of one capsule per source:
    /// 云空间 = 网盘+相册, 系统 = 系统/服务器/First/配对.
    private static let filters: [(String, String, [String])] = [
        ("all", "全部", []),
        ("gmail", "邮箱", ["gmail"]),
        ("android", "安卓", ["android"]),
        ("cloud", "云空间", ["drive", "album"]),
        ("honor", "荣耀", ["honor"]),
        ("accounting", "记账", ["accounting"]),
        ("system", "系统", ["system", "server", "first", "pair"]),
    ]

    private var filterIndex: Int {
        Self.filters.firstIndex { $0.0 == filter } ?? 0
    }

    private var shown: [HomeStore.NotifyItem] {
        let sources = Self.filters[filterIndex].2
        if sources.isEmpty { return store.history }
        return store.history.filter {
            sources.contains($0.source ?? "system") }
    }

    var body: some View {
        VStack(spacing: 0) {
            if embedded {
                HStack(spacing: 10) {
                    Text("通知")
                        .font(.headline)
                        .foregroundStyle(YangTheme.text)
                    Spacer()
                    clearButton
                    Button {
                        YangAPI.haptic()
                        onBack()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(YangTheme.text)
                            .frame(width: 36, height: 36)
                            .glassCapsule()
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭")
                }
                .padding(.horizontal, YangLayout.margin)
                .padding(.top, 14)
                .padding(.bottom, 4)
                .frame(maxWidth: 900)
                .frame(maxWidth: .infinity)
            } else {
                NativePageHeader(title: "通知", onBack: onBack) {
                    clearButton
                }
            }
            setupCard
            filterCapsules
            Group {
                if shown.isEmpty {
                    ScrollView {
                        VStack(spacing: 8) {
                            Spacer(minLength: 120)
                            Image(systemName: "bell.slash")
                                .font(.system(size: 26, weight: .light))
                                .foregroundStyle(YangTheme.accent)
                            Text(store.historyFailed
                                 ? "读取失败，下拉重试"
                                 : "暂无通知")
                                .font(.subheadline)
                                .foregroundStyle(YangTheme.secondary)
                            Text("左右滑动切换分类")
                                .font(.caption)
                                .foregroundStyle(YangTheme.secondary)
                            Spacer(minLength: 120)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .scrollIndicators(.hidden)
                    .refreshable { store.fetchHistory() }
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(shown.enumerated()),
                                    id: \.element.id) { index, item in
                                Button {
                                    if let raw = item.url,
                                       let url = URL(string: raw) {
                                        PendingDeepLink.open(url)
                                    }
                                } label: {
                                    NotifyRow(item: item, showDate: true)
                                        .padding(.vertical, 6)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                if index < shown.count - 1 {
                                    YangRowDivider(inset: 54)
                                }
                            }
                        }
                        .yangGroupedCard()
                        .yangPageColumn()
                    }
                    .scrollIndicators(.hidden)
                    .refreshable { store.fetchHistory() }
                }
            }
            // Swipe left/right switches category; vertical
            // scrolling and row taps keep working because the
            // gesture only fires on a clear horizontal drag.
            .simultaneousGesture(
                DragGesture(minimumDistance: 48)
                    .onEnded { value in
                        let dx = value.translation.width
                        let dy = value.translation.height
                        guard abs(dx) > 64,
                              abs(dx) > abs(dy) * 1.6 else {
                            return
                        }
                        stepFilter(dx < 0 ? 1 : -1)
                    })
            .animation(YangMotion.page, value: filter)
        }
        .onAppear {
            store.fetchHistory()
            store.fetchSettings()
        }
        .alert("清空通知记录？",
                            isPresented: $confirmClear) {
            Button("清空", role: .destructive) {
                store.clearHistory()
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func stepFilter(_ delta: Int) {
        let next = min(max(filterIndex + delta, 0),
                       Self.filters.count - 1)
        guard next != filterIndex else { return }
        YangAPI.haptic()
        withAnimation(YangMotion.spring) {
            filter = Self.filters[next].0
        }
    }

    @ViewBuilder
    private var clearButton: some View {
        if !store.history.isEmpty {
            Button("清空") { confirmClear = true }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(YangTheme.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassCapsule()
                .contentShape(Capsule())
                .buttonStyle(.plain)
        }
    }

    /// Bark 设置 + 配对区: channel choice and Android pairing
    /// status in one compact glass card.
    private var setupCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "bell.badge.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(YangTheme.accent)
                    .frame(width: 30, height: 30)
                    .glassCapsule(interactive: false)
                VStack(alignment: .leading, spacing: 2) {
                    Text("通知方式")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(YangTheme.text)
                    Text(store.notificationsMode == "yang"
                         ? "软件内接收 · 不保活"
                         : "Bark 锁屏推送 · 不耗电")
                        .font(.caption)
                        .foregroundStyle(YangTheme.secondary)
                }
                Spacer(minLength: 8)
                Picker("通知方式", selection: Binding(
                    get: { store.notificationsMode },
                    set: { store.setNotificationsMode($0) })) {
                    Text("Bark").tag("bark")
                    Text("YANG").tag("yang")
                }
                .pickerStyle(.segmented)
                .frame(width: 140)
                .accessibilityLabel("通知方式")
            }
            .padding(.vertical, 10)
            YangRowDivider(inset: 42)
            Button(action: onOpenRemote) {
                HStack(spacing: 12) {
                    Image(systemName:
                        "iphone.gen3.radiowaves.left.and.right")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(YangTheme.accent)
                        .frame(width: 30, height: 30)
                        .glassCapsule(interactive: false)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("安卓配对")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(YangTheme.text)
                        Text(pairingText)
                            .font(.caption)
                            .foregroundStyle(YangTheme.secondary)
                    }
                    Spacer(minLength: 8)
                    Circle()
                        .fill(store.androidPaired == true
                              ? YangTheme.accent
                              : YangTheme.secondary.opacity(0.45))
                        .frame(width: 8, height: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(YangTheme.secondary)
                }
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .yangGroupedCard()
        .padding(.horizontal, YangLayout.margin)
        .padding(.bottom, 4)
        .frame(maxWidth: 900)
        .frame(maxWidth: .infinity)
    }

    private var pairingText: String {
        switch store.androidPaired {
        case .some(true): return "已配对 · 安卓通知转发中"
        case .some(false): return "未配对 · 点按去配对"
        case .none: return "配对状态读取中"
        }
    }

    /// Glass capsules; the selected one scrolls into view
    /// when a swipe changes the category.
    private var filterCapsules: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Self.filters, id: \.0) { key, label, _ in
                        Button {
                            YangAPI.haptic()
                            withAnimation(YangMotion.spring) {
                                filter = key
                            }
                        } label: {
                            Text(label)
                                .font(.footnote.weight(
                                    filter == key
                                        ? .semibold : .regular))
                                .foregroundStyle(YangTheme.text)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .glassCapsule(tint: filter == key
                                    ? YangTheme.accent.opacity(0.22)
                                    : nil)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .id(key)
                    }
                }
                .padding(.horizontal, YangLayout.margin)
                .padding(.vertical, 8)
            }
            .onChange(of: filter) { value in
                withAnimation(YangMotion.spring) {
                    proxy.scrollTo(value, anchor: .center)
                }
            }
        }
    }
}
