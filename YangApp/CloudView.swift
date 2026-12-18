import SwiftUI
import UIKit

/// 云空间: 相册 + 文件 merged into one entry. A single glass
/// segmented capsule switches between the album and the drive;
/// both pages stay alive underneath so folder position, album
/// filter and scroll state survive switching back and forth.
/// All album/drive features live in AlbumView / DriveView.
enum CloudTab: String, Equatable {
    case album, files
}

struct CloudView: View {
    var initialTab: CloudTab
    var onBack: () -> Void
    @State private var tab: CloudTab
    /// Tabs mount on first visit only (5.2): both pages
    /// used to load + render under opacity 0 from entry.
    @State private var visited: Set<CloudTab> = []
    @Namespace private var segmentGlass

    init(initialTab: CloudTab? = nil,
         onBack: @escaping () -> Void) {
        let stored = UserDefaults.standard
            .string(forKey: "yang-cloud-tab")
        let start = initialTab
            ?? CloudTab(rawValue: stored ?? "") ?? .album
        self.initialTab = start
        self.onBack = onBack
        _tab = State(initialValue: start)
    }

    var body: some View {
        VStack(spacing: 0) {
            NativePageHeader(title: "云空间", onBack: onBack)
            segment
                .padding(.horizontal, YangLayout.margin)
                .padding(.bottom, 8)
                .frame(maxWidth: 900)
                .frame(maxWidth: .infinity)
                // Above both pages, always: the segment must
                // never lose a tap to a page underneath
                // （文件点不回相册， 2026-12-18).
                .zIndex(2)
            ZStack {
                if tab == .album || visited.contains(.album) {
                    AlbumView(embedded: true) { onBack() }
                        .opacity(tab == .album ? 1 : 0)
                        .allowsHitTesting(tab == .album)
                        .accessibilityHidden(tab != .album)
                        .zIndex(tab == .album ? 1 : 0)
                }
                if tab == .files || visited.contains(.files) {
                    DriveView(embedded: true) { onBack() }
                        .opacity(tab == .files ? 1 : 0)
                        .allowsHitTesting(tab == .files)
                        .accessibilityHidden(tab != .files)
                        .zIndex(tab == .files ? 1 : 0)
                }
            }
            .animation(YangMotion.page, value: tab)
        }
        .onAppear { visited.insert(tab) }
        .onChange(of: tab) { value in
            visited.insert(value)
            UserDefaults.standard.set(
                value.rawValue, forKey: "yang-cloud-tab")
        }
    }

    /// One wide glass capsule, two halves. Selected half gets
    /// the pale accent wash + semibold label (never a dark
    /// capsule hiding text), matching the home capsules.
    private var segment: some View {
        // Flat glass fill, no material band: the
        // ultraThinMaterial strip between the segment and
        // the search row read as an ugly frosted stripe
        // (2026-12-18). Selected half is a sliding
        // sky->mint capsule (matched geometry).
        HStack(spacing: 6) {
            segmentButton(.album, "相册",
                          "photo.on.rectangle.angled")
            segmentButton(.files, "文件",
                          "folder.fill")
        }
        .padding(5)
        .glassCard(radius: 24)
    }

    private func segmentButton(_ value: CloudTab, _ title: String,
                               _ symbol: String) -> some View {
        let selected = tab == value
        return HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
            Text(title)
                .font(.subheadline.weight(
                    selected ? .semibold : .regular))
        }
        .foregroundStyle(selected ? YangTheme.text
                                  : YangTheme.secondary)
        .frame(maxWidth: .infinity, minHeight: 44)
        .padding(.vertical, 4)
        .background {
            if selected {
                Capsule(style: .continuous)
                    .fill(LinearGradient(
                        colors: [YangTheme.sky.opacity(0.35),
                                 YangTheme.mint.opacity(0.35)],
                        startPoint: .leading,
                        endPoint: .trailing))
                    .matchedGeometryEffect(
                        id: "cloudSegment",
                        in: segmentGlass)
            }
        }
        .contentShape(Rectangle())
        // Tap gesture, not Button: glass layers above a
        // button swallowed its taps on iOS 26; the gesture
        // on the full half always lands. Switching also
        // drops the file-search keyboard.
        .onTapGesture {
            guard !selected else { return }
            YangAPI.haptic()
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder),
                to: nil, from: nil, for: nil)
            withAnimation(YangMotion.spring) { tab = value }
        }
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
