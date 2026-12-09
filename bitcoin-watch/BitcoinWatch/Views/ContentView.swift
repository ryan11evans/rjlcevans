import SwiftUI
import StoreKit
import UniformTypeIdentifiers
import UIKit

/// Which first-launch cover is up. Decided once, before the open count
/// increments, so an upgrade isn't treated as a new install later this session.
private struct FirstLaunch {
    var offerPro: Bool
    var showNotifications: Bool
    var showPro: Bool
    var wantsPaywall: Bool

    var isPresented: Bool { showNotifications || showPro }

    static func make() -> FirstLaunch {
        let offer = ProWalkthrough.shouldOffer()
        let notifications = !UserDefaults.shared.bool(forKey: "hasSeenOnboarding")
        return FirstLaunch(
            offerPro: offer,
            showNotifications: notifications,
            showPro: offer && !notifications,
            wantsPaywall: false
        )
    }
}

/// Stays mounted for the life of the cover so the notification intro can
/// hand off to the Pro walkthrough without dismissing.
private struct FirstLaunchCover: View {
    @Binding var launch: FirstLaunch

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.12, green: 0.11, blue: 0.10),
                         Color(red: 0.07, green: 0.06, blue: 0.06),
                         Color(red: 0.02, green: 0.02, blue: 0.02)],
                startPoint: .topLeading, endPoint: .bottom
            )
            .ignoresSafeArea()

            if launch.showNotifications {
                OnboardingView {
                    UserDefaults.shared.set(true, forKey: "hasSeenOnboarding")
                    launch.showNotifications = false
                    if launch.offerPro && !ProWalkthrough.hasSeen {
                        launch.showPro = true
                    }
                }
            } else if launch.showPro {
                ProOnboardingView(
                    onGetPro: {
                        ProWalkthrough.markSeen()
                        launch.wantsPaywall = true
                        launch.showPro = false
                    },
                    onFinish: {
                        ProWalkthrough.markSeen()
                        launch.showPro = false
                    }
                )
                .onAppear { ProWalkthrough.markSeen() }
            }
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var service: PriceService
    @StateObject private var statsService = StatsService.shared
    @ObservedObject private var alertService = AlertService.shared
    @ObservedObject private var reviewManager = ReviewManager.shared
    @ObservedObject private var appLock = AppLockService.shared
    @ObservedObject private var stackPrompt = StackEverywherePrompt.shared
    @ObservedObject private var paywallRouter = PaywallRouter.shared
    @State private var showAlertSheet = false
    @State private var pendingPaywallTrigger: PaywallTrigger?
    @State private var showCalculator = false
    @State private var showDCA = false
    @State private var showCompare = false
    @State private var showSettings = false
    @State private var showHalving = false
    /// Notification intro and the Pro walkthrough share one cover so the
    /// second page doesn't present while the first is still dismissing.
    @State private var firstLaunch = FirstLaunch.make()
    @Environment(\.requestReview) private var requestReview
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.displayScale) private var displayScale

    /// Wide, two-pane layout whenever the window's horizontal size class is
    /// `.regular` (unfolded iPhone Duo inner display, iPad, landscape Plus/Max).
    /// Driven purely by size class, never by hinge state or screen size: per
    /// Apple's iPhone Duo guidance the hinge is an interaction signal, not a
    /// layout input, and a compact window (e.g. side-by-side multitasking on the
    /// unfolded Duo, iPad Split View) must get the single-pane layout.
    private var isWide: Bool {
        horizontalSizeClass == .regular
    }

    var body: some View {
        NavigationStack {
            ZStack {
                MainScreenBackground()

                if isWide {
                    wideLayout
                } else {
                    compactLayout
                }
            }
            .navigationTitle("Bitcoin")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .task {
                await statsService.fetch()
                ReviewManager.shared.recordOpen()
                let price = service.currentPrice?.usd
                let gain = price.flatMap { HoldingsService.shared.gain(at: $0) }
                // Good moment: opening to a meaningful profit. Fallback after
                // enough opens so we still ask people who never hit one.
                if let gain, gain.pct >= 0.05 {
                    ReviewManager.shared.markGoodMoment()
                } else if ReviewManager.shared.openCount == 10 {
                    ReviewManager.shared.markGoodMoment()
                }
                ReviewManager.shared.noteReviewDecisionFinished()
                // Never the same session as the review dialog above.
                StackEverywherePrompt.shared.considerDeferredFirstShow()
                StackEverywherePrompt.shared.considerProfitableOpen(isProfitable: (gain?.pct ?? -1) > 0)
            }
            .onChange(of: reviewManager.shouldPrompt) { _, prompt in
                guard prompt else { return }
                Task {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    requestReview()
                    reviewManager.shouldPrompt = false
                }
            }
            .sheet(isPresented: $showAlertSheet) {
                PriceAlertView(currentBTCPrice: service.currentPrice?.usd ?? 0)
            }
            .sheet(isPresented: $showCalculator) {
                SatoshiConverterView(btcPrice: service.currentPrice?.usd ?? 0)
            }
            .sheet(isPresented: $showDCA) {
                CalculatorsView(currentPrice: service.currentPrice?.usd)
            }
            .sheet(isPresented: $showCompare) {
                CompareView()
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .sheet(isPresented: $showHalving) {
                HalvingView(currentPrice: service.currentPrice?.usd)
            }
            .fullScreenCover(
                isPresented: Binding(
                    get: { firstLaunch.isPresented },
                    set: { presented in
                        if !presented {
                            firstLaunch.showNotifications = false
                            firstLaunch.showPro = false
                        }
                    }
                ),
                onDismiss: {
                    ProWalkthrough.suppressOtherPrompts = false
                    guard firstLaunch.wantsPaywall else { return }
                    firstLaunch.wantsPaywall = false
                    Task { @MainActor in
                        // Let the cover finish dismissing before the paywall sheet.
                        try? await Task.sleep(nanoseconds: 450_000_000)
                        if appLock.isLocked {
                            pendingPaywallTrigger = .onboarding
                        } else {
                            presentPaywall(.onboarding)
                        }
                    }
                }
            ) {
                FirstLaunchCover(launch: $firstLaunch)
            }
            .sheet(item: $paywallRouter.trigger) { trigger in
                PaywallView(trigger: trigger)
            }
            .sheet(isPresented: $stackPrompt.isPresented) {
                StackEverywhereView()
            }
            .onOpenURL { url in
                guard let trigger = TapBTCLink.paywallTrigger(from: url) else { return }
                // Face ID stays in front. Remember the tap and present after unlock
                // so the paywall's stack preview isn't shown over the lock.
                if appLock.isLocked {
                    pendingPaywallTrigger = trigger
                } else {
                    presentPaywall(trigger)
                }
            }
            .onChange(of: appLock.isLocked) { _, locked in
                guard !locked, let trigger = pendingPaywallTrigger else { return }
                pendingPaywallTrigger = nil
                presentPaywall(trigger)
            }
            .toolbar {
                // Separate items, each with a title + SF Symbol (not HStacks of
                // bare Images): on iPhone Duo's folded outer display the system
                // moves bars vertically down the side, and only shows items it
                // can render as an icon — custom-view items are left out. The
                // title also labels the item in overflow menus / VoiceOver.
                // Adjacent items in the same placement still auto-group into a
                // shared Liquid Glass pill on iOS 26.
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showAlertSheet = true
                    } label: {
                        // Explicit Label (title + icon) keeps the button visible in
                        // vertical bars; styling the icon itself survives iOS 26
                        // toolbar glass, which ignores foregroundStyle on the Button.
                        Label {
                            Text("Alerts")
                        } icon: {
                            Image(systemName: alertService.alertEnabled ? "bell.fill" : "bell")
                                .foregroundStyle(alertService.alertEnabled ? Color.orange : Color.secondary)
                        }
                    }
                    .tint(alertService.alertEnabled ? .orange : nil)
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Settings", systemImage: "gearshape") {
                        showSettings = true
                    }
                    .foregroundStyle(.secondary)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Compare", systemImage: "chart.bar.xaxis") {
                        showCompare = true
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("More", systemImage: "ellipsis.circle") {
                        Button("DCA Calculator", systemImage: "chart.line.uptrend.xyaxis") {
                            showDCA = true
                        }
                        Button("Satoshi Converter", systemImage: "plusminus") {
                            showCalculator = true
                        }
                        // ShareLink lets the system anchor the share sheet to
                        // this control (popover on wide screens) instead of a
                        // hand-placed popover in the middle of the window.
                        if let price = service.currentPrice {
                            ShareLink(item: RenderedShareImage { renderShareCard(price: price) },
                                      subject: Text("Bitcoin is \(price.formatted)"),
                                      message: Text(verbatim: RenderedShareImage.appLink),
                                      preview: SharePreview("Bitcoin is \(price.formatted)")) {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                        } else {
                            Button("Share", systemImage: "square.and.arrow.up") {}
                                .disabled(true)
                        }
                    }
                }
            }
        }
    }

    private var compactLayout: some View {
        FittedRefreshColumn(onRefresh: refreshAll) {
            VStack(spacing: 0) {
                PriceHeaderView(price: service.currentPrice,
                               isLoading: service.isLoading,
                               change24h: statsService.stats?.change24h,
                               error: service.error)
                    .padding(.top, 10)
                    .padding(.horizontal, 16)

                VStack(spacing: 12) {
                    BTCChartView(statsService: statsService)
                    PortfolioCardView(
                        currentPrice: service.currentPrice?.usd,
                        change24h: statsService.stats?.change24h
                    )
                    BitcoinInfoView(
                        stats: statsService.stats,
                        currentPrice: service.currentPrice?.usd,
                        chartLow: statsService.chartData.map(\.price).min(),
                        chartHigh: statsService.chartData.map(\.price).max(),
                        fearGreed: statsService.fearGreed,
                        onTapHalving: { showHalving = true }
                    )
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
        }
    }

    private func refreshAll() async {
        await service.fetchPrice()
        await statsService.fetch()
    }

    /// Shared top/side insets for both wide-layout panes, kept identical so
    /// nothing drifts out of alignment across the divider.
    private let wideTopPadding: CGFloat = 28
    private let wideHorizontalPadding: CGFloat = 20
    /// Shared max width for the right pane's portfolio card + stat grid, so
    /// their edges line up instead of the card and tiles using different caps.
    private let wideRightColumnMaxWidth: CGFloat = 560
    /// Below this pane width (e.g. ~470pt panes on the unfolded Duo) the stat
    /// tiles keep the phone's 2-up rows; 3 columns there would be narrower
    /// than on a regular iPhone.
    private let wideStatGridMinPaneWidth: CGFloat = 560
    /// Price size in the wide layout. An explicit point size, not a scale of
    /// the phone price, so the glyphs stay sharp and the column accounts for them.
    private let widePriceFontSize: CGFloat = 65

    /// Two-pane layout for the unfolded iPhone Duo main display (and other
    /// wide/regular-width screens).
    ///
    /// iOS 27.1+: `ArrangementView` with the `.split` style puts the panes side
    /// by side when the window is wider than tall (stacked when taller) and,
    /// when the Duo is partially folded, moves them to either side of the
    /// fold (an active "division" reserved region) so nothing sits in it.
    /// Earlier iOS (iPad, landscape Plus/Max): the original HStack + seam.
    @ViewBuilder
    private var wideLayout: some View {
        if #available(iOS 27.1, *) {
            ArrangementView {
                wideLeftPane
            } secondary: {
                wideRightPane
            }
            .arrangementViewStyle(.split)
        } else {
            HStack(alignment: .top, spacing: 0) {
                wideLeftPane
                GlassSeam()
                wideRightPane
            }
        }
    }

    /// Price + chart pane of the wide layout.
    private var wideLeftPane: some View {
        GeometryReader { geo in
            FittedRefreshColumn(onRefresh: refreshAll) {
                VStack(spacing: 0) {
                    PriceHeaderView(price: service.currentPrice,
                                   isLoading: service.isLoading,
                                   change24h: statsService.stats?.change24h,
                                   error: service.error,
                                   priceFontSize: widePriceFontSize)
                        .padding(.top, wideTopPadding)
                        .padding(.bottom, 16)

                    // Chart grows to fill the pane's leftover height so the
                    // left pane doesn't end in a dead void under a much
                    // taller right pane — but never taller than 0.75× its
                    // width, so a tall pane doesn't give a narrow, tall
                    // price chart. Never shorter than the phone's 140pt.
                    // The 300pt reserve leaves room for the price header
                    // (including the updated caption) without forcing the
                    // column a few points past the pane, which would re-open
                    // the small scroll the fitted column is here to prevent.
                    BTCChartView(statsService: statsService,
                                 chartHeight: max(140, min(geo.size.height - 300,
                                                           (geo.size.width - 2 * wideHorizontalPadding) * 0.75)))
                }
                .padding(.horizontal, wideHorizontalPadding)
                .padding(.bottom, 12)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// Portfolio + stats pane of the wide layout.
    private var wideRightPane: some View {
        GeometryReader { geo in
            FittedRefreshColumn(onRefresh: refreshAll) {
                // Card and stat grid share one width cap and one set of
                // side insets so their edges align.
                VStack(spacing: 12) {
                    PortfolioCardView(
                        currentPrice: service.currentPrice?.usd,
                        change24h: statsService.stats?.change24h
                    )

                    BitcoinInfoView(
                        stats: statsService.stats,
                        currentPrice: service.currentPrice?.usd,
                        chartLow: statsService.chartData.map(\.price).min(),
                        chartHigh: statsService.chartData.map(\.price).max(),
                        fearGreed: statsService.fearGreed,
                        onTapHalving: { showHalving = true },
                        wide: geo.size.width >= wideStatGridMinPaneWidth,
                        tileInset: 0
                    )
                }
                .frame(maxWidth: wideRightColumnMaxWidth)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, wideHorizontalPadding)
                .padding(.top, wideTopPadding)
                .padding(.bottom, 12)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// Opens the paywall, dismissing whatever sheet is up so the deep link
    /// from My Stack isn't hidden underneath it.
    private func presentPaywall(_ trigger: PaywallTrigger) {
        let busy = showAlertSheet || showCalculator || showDCA || showCompare
            || showSettings || showHalving || stackPrompt.isPresented
            || paywallRouter.trigger != nil || paywallRouter.editorOpen
        showAlertSheet = false
        showCalculator = false
        showDCA = false
        showCompare = false
        showSettings = false
        showHalving = false
        stackPrompt.isPresented = false
        paywallRouter.trigger = nil
        if paywallRouter.editorOpen {
            paywallRouter.dismissEditorToken += 1
        }
        if busy {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 450_000_000)
                paywallRouter.trigger = trigger
            }
        } else {
            paywallRouter.trigger = trigger
        }
    }

    /// Renders the price share card at the current display's scale. Called
    /// lazily by ShareLink when the user actually shares.
    @MainActor
    private func renderShareCard(price: BitcoinPrice) -> UIImage? {
        // Include the user's P&L brag on the card, Pro + cost basis only.
        let gainPct: Double? = ProService.shared.isPro
            ? HoldingsService.shared.gain(at: price.usd)?.pct
            : nil
        let card = ShareCardView(
            price: price,
            change24h: statsService.stats?.change24h,
            chartPrices: statsService.chartData.map { $0.price },
            holdingsGainPct: gainPct
        )
        .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: card)
        renderer.scale = displayScale
        return renderer.uiImage
    }
}

struct PriceHeaderView: View {
    let price: BitcoinPrice?
    let isLoading: Bool
    let change24h: Double?
    var error: String? = nil
    /// 60pt on phones; the wide (two-pane) layout passes a larger size.
    var priceFontSize: CGFloat = 60

    @Environment(\.colorScheme) private var colorScheme
    /// True while the latest tick was an increase, so the flash matches the chip.
    @State private var flashUp: Bool? = nil
    /// Scales the hero price with Dynamic Type (1.0 at the default size);
    /// `.minimumScaleFactor` below keeps it on one line at large sizes.
    @ScaledMetric(relativeTo: .largeTitle) private var priceScale: CGFloat = 1

    private var restingPriceColor: Color {
        colorScheme == .dark ? .white : Color(red: 0.11, green: 0.09, blue: 0.08)
    }

    private var priceColor: Color {
        if let flashUp {
            return TrendTone.color(up: flashUp, scheme: colorScheme)
        }
        return restingPriceColor
    }

    var body: some View {
        VStack(spacing: 8) {
            pairLabel

            ViewThatFits(in: .horizontal) {
                priceRow
                VStack(spacing: 6) {
                    priceText
                    if let change = change24h {
                        ChangeBadge(change: change)
                    }
                }
            }

            UpdatedCaption(price: price, error: error, isLoading: isLoading)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 12)
        .onChange(of: price?.usd) { old, new in
            guard let old, let new, old != new else { return }
            let up = new > old
            withAnimation(.easeIn(duration: 0.1)) { flashUp = up }
            withAnimation(.easeOut(duration: 0.55).delay(0.18)) { flashUp = nil }
        }
    }

    private var pairLabel: some View {
        let code = AppCurrency.current.code
        return HStack(spacing: 5) {
            Image(systemName: "bitcoinsign.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.orange)
            Text("BTC")
                .font(.caption.weight(.bold))
                .foregroundStyle(.primary)
            Text("/")
                .font(.caption.weight(.bold))
                .foregroundStyle(.tertiary)
            Text(code)
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06))
                .overlay(
                    Capsule()
                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08), lineWidth: 1)
                )
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Bitcoin price in \(code)")
    }

    private var priceRow: some View {
        HStack(alignment: .center, spacing: 10) {
            priceText
                .layoutPriority(1)
            if let change = change24h {
                ChangeBadge(change: change)
                    .fixedSize(horizontal: true, vertical: true)
            }
        }
    }

    private var priceText: some View {
        Text(price?.formatted ?? "---")
            .font(.system(size: priceFontSize * priceScale, weight: .bold, design: .rounded))
            .monospacedDigit()
            .minimumScaleFactor(0.4)
            .lineLimit(1)
            .foregroundStyle(price == nil ? Color.secondary : priceColor)
            .contentTransition(.numericText())
            .animation(.snappy(duration: 0.35), value: price?.usd)
    }
}

struct ChangeBadge: View {
    let change: Double
    @Environment(\.colorScheme) private var colorScheme

    private var isUp: Bool { change >= 0 }
    private var tint: Color { TrendTone.color(up: isUp, scheme: colorScheme) }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: isUp ? "arrow.up.right" : "arrow.down.right")
                .font(.system(size: 10, weight: .bold))
            Text(String(format: "%+.1f%%", change))
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .monospacedDigit()
                .contentTransition(.numericText())
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(tint.opacity(colorScheme == .dark ? 0.18 : 0.14))
                .overlay(Capsule().strokeBorder(tint.opacity(0.30), lineWidth: 1))
        )
        .animation(.snappy(duration: 0.35), value: change)
        .accessibilityLabel("\(isUp ? "Up" : "Down") \(String(format: "%.1f", abs(change))) percent")
    }
}

/// Live "Updated 2m ago" caption. Sits under the price so it is on screen
/// without scrolling. Errors and the empty state keep the old wording.
private struct UpdatedCaption: View {
    let price: BitcoinPrice?
    let error: String?
    let isLoading: Bool

    var body: some View {
        HStack(spacing: 6) {
            if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .tint(.orange)
            }
            caption
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(minHeight: 18)
        .multilineTextAlignment(.center)
    }

    @ViewBuilder
    private var caption: some View {
        if let error {
            Text("Error: \(error)")
                .foregroundStyle(.red)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        } else if let price {
            // Tick once a second so "just now" gives way to "8s ago" on time.
            TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: 1)) { context in
                let line = Self.statusLine(timestamp: price.timestamp, now: context.date)
                Text(line)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .accessibilityLabel(line)
            }
        } else {
            Text("Fetching...")
        }
    }

    /// Ages under this read as "just now". The fetch clock can sit a moment
    /// ahead of the device, and the abbreviated formatter then says "in 0s".
    private static let justNowThreshold: TimeInterval = 8

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    /// Never describes the timestamp as in the future. A stamp ahead of `now`
    /// is treated as now, and anything younger than `justNowThreshold` — or a
    /// formatter result that still starts with "in" — is "Updated just now".
    static func statusLine(timestamp: Date, now: Date) -> String {
        let clamped = min(timestamp, now)
        if now.timeIntervalSince(clamped) < justNowThreshold {
            return "Updated just now"
        }
        let formatted = relative.localizedString(for: clamped, relativeTo: now)
        if formatted.lowercased().hasPrefix("in") {
            return "Updated just now"
        }
        return "Updated \(formatted)"
    }
}

/// A share-card image for `ShareLink`, rendered only when the share sheet
/// asks for it (so nothing is rendered on every price tick). Exported as PNG.
struct RenderedShareImage: Transferable {
    static let appLink = "https://rjlcevans.com/tapbtc"

    let render: @MainActor @Sendable () -> UIImage?

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { item in
            guard let data = await item.render()?.pngData() else {
                throw CocoaError(.fileWriteUnknown)
            }
            return data
        }
        .suggestedFileName("TapBTC.png")
    }
}

/// Warm paper in light mode, near-black with an orange glow in dark mode.
/// The glow sits behind the price so the screen reads as one surface.
private struct MainScreenBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            (scheme == .dark
                ? Color(red: 0.06, green: 0.05, blue: 0.045)
                : Color(red: 0.96, green: 0.94, blue: 0.91))
            RadialGradient(
                colors: [
                    Color.orange.opacity(scheme == .dark ? 0.38 : 0.24),
                    Color.orange.opacity(scheme == .dark ? 0.10 : 0.07),
                    Color.clear
                ],
                center: UnitPoint(x: 0.5, y: -0.05),
                startRadius: 8,
                endRadius: 480
            )
            LinearGradient(
                colors: [.clear, Color.black.opacity(scheme == .dark ? 0.38 : 0.04)],
                startPoint: .center,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }
}

/// Pins the price screen when the column fits, and scrolls only when it does not.
///
/// `.refreshable` installs a `UIRefreshControl`, which forces
/// `alwaysBounceVertical`. The page then rubber-bands up and down even when
/// the content fits, and after the control ends the offset often rests a few
/// points off zero.
///
/// The column is always a scroll view, so a short screen (the Duo outer
/// display, a small phone, large Dynamic Type) can reach the bottom tiles.
/// Scrolling stays enabled until the ideal content height is known. That
/// height is measured with an unbounded vertical proposal — a tight frame
/// used to compress the stack to the viewport, the measurement then reported
/// "it fits", and `.clipped()` cut the tiles off with no way to scroll.
/// When the ideal height is within the scroll view's bounds, scrolling is
/// disabled and a downward drag eases back to exactly 0.
private struct FittedRefreshColumn<Content: View>: View {
    let onRefresh: () async -> Void
    let content: Content

    /// Ideal height of the column at the viewport's width. 0 until measured.
    @State private var contentHeight: CGFloat = 0
    /// Scroll view bounds height. 0 until UIKit has laid the scroll view out.
    @State private var viewportHeight: CGFloat = 0
    @State private var pull: CGFloat = 0
    @State private var refreshing = false
    @State private var armed = false
    @State private var armTick = 0

    private let triggerDistance: CGFloat = 64

    init(onRefresh: @escaping () async -> Void, @ViewBuilder content: () -> Content) {
        self.onRefresh = onRefresh
        self.content = content()
    }

    /// Scroll until both measurements exist and the column is shorter than
    /// the scroll view. Unknown height must not take the locked path: that
    /// path used to clip whatever didn't fit.
    private var overflows: Bool {
        guard contentHeight > 1, viewportHeight > 1 else { return true }
        return contentHeight > viewportHeight + 1
    }

    var body: some View {
        let scroll = ScrollView {
            columnContent
                .background {
                    ZStack {
                        ScrollViewportLock(lockToTop: !overflows) { height in
                            guard abs(height - viewportHeight) > 0.5 else { return }
                            viewportHeight = height
                        }
                        if overflows {
                            ScrollRestLock()
                        }
                    }
                    .accessibilityHidden(true)
                }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .scrollDisabled(!overflows)

        ZStack(alignment: .top) {
            if !overflows && (refreshing || pull > 6) {
                ProgressView()
                    .controlSize(.regular)
                    .tint(.orange)
                    .padding(.top, 8)
                    .opacity(refreshing ? 1 : min(1, Double(pull / 36)))
                    .accessibilityHidden(!refreshing)
                    .accessibilityLabel("Refreshing")
            }
            Group {
                if overflows {
                    scroll.refreshable { await onRefresh() }
                } else {
                    scroll
                        .offset(y: pull)
                        .simultaneousGesture(pullGesture)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .onPreferenceChange(ColumnHeightKey.self) { height in
            guard height > 1, abs(height - contentHeight) > 0.5 else { return }
            contentHeight = height
        }
        .accessibilityAction(named: Text("Refresh")) {
            Task { await performRefresh() }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: armTick)
    }

    /// Ideal height at the width on offer. The vertical proposal is nil, so a
    /// short viewport cannot squeeze the tiles and hide the overflow.
    private var columnContent: some View {
        IdealHeightLayout {
            content
        }
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: ColumnHeightKey.self, value: proxy.size.height)
            }
        }
    }

    private var pullGesture: some Gesture {
        DragGesture(minimumDistance: 14, coordinateSpace: .local)
            .onChanged { value in
                guard !refreshing else { return }
                let dy = value.translation.height
                let dx = value.translation.width
                let vertical = dy > 0 && dy > abs(dx) * 1.15
                let armedNow = vertical && dy > triggerDistance
                if armedNow && !armed { armTick += 1 }
                armed = armedNow
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    pull = vertical ? resistedPull(dy) : 0
                }
            }
            .onEnded { value in
                let dy = value.translation.height
                let dx = value.translation.width
                let shouldRefresh = !refreshing && dy > triggerDistance && dy > abs(dx) * 1.15
                armed = false
                if shouldRefresh {
                    Task { await performRefresh() }
                } else if !refreshing {
                    withAnimation(.easeOut(duration: 0.22)) { pull = 0 }
                }
            }
    }

    /// Tracks the finger, then eases off so a long drag cannot throw the page.
    private func resistedPull(_ distance: CGFloat) -> CGFloat {
        let travel = max(0, distance)
        let linear: CGFloat = 78
        if travel <= linear { return travel * 0.72 }
        let extra = travel - linear
        return linear * 0.72 + 36 * (1 - exp(-extra / 140))
    }

    private func performRefresh() async {
        guard !refreshing else { return }
        refreshing = true
        withAnimation(.easeOut(duration: 0.18)) { pull = 56 }
        await onRefresh()
        withAnimation(.easeOut(duration: 0.22)) { pull = 0 }
        refreshing = false
    }
}

private struct ColumnHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Reports the child's height at the proposed width and an unbounded height.
/// A parent that proposes the viewport height cannot compress this; the result
/// is the height the column actually needs, which is what the scroll decision uses.
private struct IdealHeightLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let fitted = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? fitted.width, height: fitted.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let width = bounds.width > 0 ? bounds.width : (proposal.width ?? 0)
        let fitted = child.sizeThatFits(ProposedViewSize(width: width, height: nil))
        child.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: width, height: fitted.height)
        )
    }
}

/// Reads the scroll view's laid-out height (the real viewport, including a
/// short Duo outer display) and, once the column fits, refuses bounce and
/// pins the offset so the locked page cannot drift.
private struct ScrollViewportLock: UIViewRepresentable {
    var lockToTop: Bool
    var onViewport: (CGFloat) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.onLayout = { [weak coordinator = context.coordinator] host in
            coordinator?.sync(from: host)
        }
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        context.coordinator.lockToTop = lockToTop
        context.coordinator.onViewport = onViewport
        context.coordinator.sync(from: uiView)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(lockToTop: lockToTop, onViewport: onViewport)
    }

    final class Coordinator {
        var lockToTop: Bool
        var onViewport: (CGFloat) -> Void
        private var lastReported: CGFloat = 0

        init(lockToTop: Bool, onViewport: @escaping (CGFloat) -> Void) {
            self.lockToTop = lockToTop
            self.onViewport = onViewport
        }

        func sync(from view: UIView) {
            guard let scroll = view.enclosingScrollView() else { return }
            let height = scroll.bounds.height
            if height > 1, abs(height - lastReported) > 0.5 {
                lastReported = height
                let report = onViewport
                DispatchQueue.main.async {
                    report(height)
                }
            }
            guard lockToTop else { return }
            if scroll.bounces { scroll.bounces = false }
            if scroll.alwaysBounceVertical { scroll.alwaysBounceVertical = false }
            guard !scroll.isDragging, !scroll.isTracking, !scroll.isDecelerating else { return }
            guard scroll.refreshControl?.isRefreshing != true else { return }
            let top = -scroll.adjustedContentInset.top
            guard abs(scroll.contentOffset.y - top) > 0.5 else { return }
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: top), animated: false)
        }
    }

    final class ProbeView: UIView {
        var onLayout: ((UIView) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            onLayout?(self)
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?(self)
        }
    }
}

/// Reaches the enclosing scroll view and undoes `UIRefreshControl`'s
/// always-bounce, then snaps a leftover overscroll back to the resting offset
/// once the finger is up. Real scrolling (content taller than the view) is
/// left alone.
private struct ScrollRestLock: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> LockView {
        let view = LockView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.onLayout = { [weak coordinator = context.coordinator] host in
            coordinator?.attach(from: host)
        }
        return view
    }

    func updateUIView(_ uiView: LockView, context: Context) {
        context.coordinator.attach(from: uiView)
    }

    static func dismantleUIView(_ uiView: LockView, coordinator: Coordinator) {
        coordinator.invalidate()
    }

    final class Coordinator: NSObject {
        private var offsetObservation: NSKeyValueObservation?
        private var sizeObservation: NSKeyValueObservation?
        private var snapping = false

        func attach(from view: UIView) {
            guard let scroll = view.enclosingScrollView() else { return }
            guard offsetObservation == nil else {
                tune(scroll)
                return
            }
            offsetObservation = scroll.observe(\.contentOffset, options: [.new]) { [weak self] scroll, _ in
                self?.tuneOnMain(scroll)
            }
            sizeObservation = scroll.observe(\.contentSize, options: [.new]) { [weak self] scroll, _ in
                self?.tuneOnMain(scroll)
            }
            tune(scroll)
        }

        func invalidate() {
            offsetObservation?.invalidate()
            sizeObservation?.invalidate()
            offsetObservation = nil
            sizeObservation = nil
        }

        private func tuneOnMain(_ scroll: UIScrollView) {
            if Thread.isMainThread {
                tune(scroll)
            } else {
                DispatchQueue.main.async { [weak self] in self?.tune(scroll) }
            }
        }

        private func tune(_ scroll: UIScrollView) {
            let taller = scroll.contentSize.height > scroll.bounds.height + 1
            if scroll.alwaysBounceVertical != taller {
                scroll.alwaysBounceVertical = taller
            }
            guard !snapping else { return }
            guard !scroll.isDragging, !scroll.isTracking, !scroll.isDecelerating else { return }
            guard scroll.refreshControl?.isRefreshing != true else { return }
            let resting = -scroll.adjustedContentInset.top
            // Stuck above the top after the refresh control let go.
            guard scroll.contentOffset.y < resting - 0.5 else { return }
            snapping = true
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: resting), animated: false)
            snapping = false
        }
    }

    final class LockView: UIView {
        var onLayout: ((UIView) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            onLayout?(self)
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?(self)
        }
    }
}

private extension UIView {
    func enclosingScrollView() -> UIScrollView? {
        var current: UIView? = superview
        while let view = current {
            if let scroll = view as? UIScrollView { return scroll }
            current = view.superview
        }
        return nil
    }
}
