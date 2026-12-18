import SwiftUI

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
                .padding(.bottom, 12)
                .frame(maxWidth: 900)
                .frame(maxWidth: .infinity)
            ZStack {
                AlbumView(embedded: true) { onBack() }
                    .opacity(tab == .album ? 1 : 0)
                    .allowsHitTesting(tab == .album)
                    .accessibilityHidden(tab != .album)
                DriveView(embedded: true) { onBack() }
                    .opacity(tab == .files ? 1 : 0)
                    .allowsHitTesting(tab == .files)
                    .accessibilityHidden(tab != .files)
            }
            .animation(YangMotion.page, value: tab)
        }
        .background(YangBackground())
        .onChange(of: tab) { value in
            UserDefaults.standard.set(
                value.rawValue, forKey: "yang-cloud-tab")
        }
    }

    /// One wide glass capsule, two halves. Selected half gets
    /// the pale accent wash + semibold label (never a dark
    /// capsule hiding text), matching the home capsules.
    private var segment: some View {
        // Plain material capsule, no glassEffect container:
        // the iOS 26 glass layer over the whole segment was
        // swallowing the buttons' taps (2026-12-18).
        HStack(spacing: 6) {
            segmentButton(.album, "相册",
                          "photo.on.rectangle.angled")
            segmentButton(.files, "文件",
                          "folder.fill")
        }
        .padding(5)
        .background(.ultraThinMaterial,
                    in: RoundedRectangle(cornerRadius: 22,
                                         style: .continuous))
    }

    private func segmentButton(_ value: CloudTab, _ title: String,
                               _ symbol: String) -> some View {
        let selected = tab == value
        return Button {
            guard !selected else { return }
            YangAPI.haptic()
            withAnimation(YangMotion.spring) { tab = value }
        } label: {
            HStack(spacing: 7) {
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
                        .fill(YangTheme.accent.opacity(0.18))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
