import Foundation
import SwiftUI
import UIKit

/// Global approval dialog: Android pairing requests. Polled
/// while the app is in the foreground (the push notification
/// also deep-links here); approving always runs Face ID first.
/// (Web admin login approvals retired with the web admin.)
@MainActor
final class ApprovalCenter: ObservableObject {
    struct PairRequest: Identifiable {
        var id: String
        var name: String
        var model: String
        var ip: String
        var at: Double
    }


    @Published var pairRequest: PairRequest?
    @Published var toast: String?
    @Published var deciding = false

    private var seenPair: Set<String> = []
    private var timer: Timer?
    private var polling = false
    /// A deep link (push tap) asked for a specific request; show it
    /// even if an earlier poll already marked it seen.
    private var forcedPairID: String?

    func start() {
        guard timer == nil else { return }
        Task { await poll() }
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.poll() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Push tap: /tools/remote/#pair=<id>.
    func focus(pairID: String? = nil) {
        if let pairID { forcedPairID = pairID }
        Task { await poll() }
    }

    func poll() async {
        // Foreground only (5.2): the 5s timer also fired
        // during resign-active transitions; a pairing push
        // deep-link still forces an immediate poll on open.
        guard UIApplication.shared.applicationState == .active
        else { return }
        // A request left on screen past its 5-minute life
        // can only fail; retire it so polling resumes.
        if let current = pairRequest, current.at > 0,
           Date().timeIntervalSince1970 - current.at > 300 {
            pairRequest = nil
            showToast("配对请求已过期")
        }
        guard !polling, pairRequest == nil else { return }
        polling = true
        defer { polling = false }
        // Pairing requests read with the iOS owner token so the
        // dialog can appear on the home screen too (approval
        // itself still requires Face ID).
        guard let object = try? await YangAPI.json(
                "/api/device/pair-requests", authorized: true),
              let items = object["items"] as? [[String: Any]]
        else { return }
        for item in items {
            guard let id = item["id"] as? String else { continue }
            guard !seenPair.contains(id) || id == forcedPairID
            else { continue }
            seenPair.insert(id)
            forcedPairID = nil
            pairRequest = PairRequest(
                id: id,
                name: item["name"] as? String ?? "",
                model: item["model"] as? String ?? "",
                ip: item["ip"] as? String ?? "",
                at: (item["at"] as? NSNumber)?.doubleValue ?? 0)
            YangAPI.haptic()
            return
        }
    }

    func decidePair(_ request: PairRequest, approve: Bool) async {
        guard !deciding else { return }
        deciding = true
        defer { deciding = false }
        if approve {
            guard await FaceAuth.authenticate(reason: "批准配对")
            else {
                showToast("面容验证未通过")
                return
            }
        }
        do {
            _ = try await YangAPI.json(
                "/api/device/pair-request/" + (approve ? "approve" : "reject"),
                method: "POST", body: ["id": request.id],
                authorized: true)
            pairRequest = nil
            showToast(approve ? "已允许配对" : "已拒绝")
            YangAPI.diag(approve ? "pair_approved"
                                 : "pair_rejected")
        } catch let error as YangAPI.APIError
            where error.status == 0 {
            // Transport failure wrapped as APIError(status 0):
            // not expiry — keep the dialog for a retry.
            showToast("网络异常，请重试")
            YangAPI.diag("pair_decide_network_failed",
                         error.message)
            return
        } catch let error as YangAPI.APIError {
            // Server answered: expired or already decided.
            pairRequest = nil
            showToast(error.message)
            YangAPI.diag("pair_decide_rejected", error.message)
        } catch {
            // Network failure is not expiry: keep the dialog
            // (it was marked seen, so dismissing loses it).
            showToast("网络异常，请重试")
            return
        }
        await poll()
    }

    private var lastToastAt = Date.distantPast
    private func showToast(_ text: String) {
        let now = Date()
        if toast == text,
           now.timeIntervalSince(lastToastAt) < 4 { return }
        lastToastAt = now
        toast = text
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if self?.toast == text { self?.toast = nil }
        }
    }
}

/// The approval dialog, presented over any screen.
/// Custom glass card instead of a system alert so the dialog
/// refracts the screen behind it like the rest of YANG; the
/// decide flow (Face ID first, then the request) is unchanged,
/// and there is no tap-outside dismissal, same as the alert.
struct ApprovalDialogs: ViewModifier {
    @ObservedObject var center: ApprovalCenter

    func body(content: Content) -> some View {
        content
            .overlay {
                if let request = center.pairRequest {
                    approvalCard(
                        symbol: "iphone",
                        title: "配对请求",
                        message: pairText(request),
                        onReject: {
                            Task {
                                await center.decidePair(request,
                                                        approve: false)
                            }
                        },
                        onApprove: {
                            Task {
                                await center.decidePair(request,
                                                        approve: true)
                            }
                        })
                }
            }
            .overlay(alignment: .bottom) {
                if let toast = center.toast {
                    ToastView(text: toast)
                        .padding(.bottom, 28)
                        .transition(.move(edge: .bottom)
                            .combined(with: .opacity))
                }
            }
            .animation(YangMotion.spring,
                       value: center.pairRequest?.id)
            .animation(YangMotion.spring,
                       value: center.toast)
    }

    private func approvalCard(symbol: String, title: String,
                              message: String,
                              onReject: @escaping () -> Void,
                              onApprove: @escaping () -> Void)
        -> some View {
        ZStack {
            YangTheme.text.opacity(0.18)
                .ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: symbol)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(YangTheme.accent)
                    .frame(width: 52, height: 52)
                    .glassCapsule(interactive: false)
                VStack(spacing: 8) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(YangTheme.text)
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(YangTheme.secondary)
                        .lineSpacing(3)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                YangGlassContainer(spacing: 12) {
                    HStack(spacing: 10) {
                        Button(action: onReject) {
                            Text("拒绝")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                        }
                        .yangGlassButton()
                        Button(action: onApprove) {
                            Text("允许")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                        }
                        .yangGlassButton(prominent: true)
                    }
                    .disabled(center.deciding)
                    .opacity(center.deciding ? 0.55 : 1)
                }
            }
            .padding(24)
            .frame(maxWidth: 420)
            .glassCard(radius: YangLayout.radiusHero)
            .padding(.horizontal, 24)
        }
        .transition(.scale(scale: 0.92).combined(with: .opacity))
        .accessibilityAddTraits(.isModal)
    }

    private func pairText(_ request: ApprovalCenter.PairRequest) -> String {
        let model = request.model.isEmpty ? "安卓设备" : request.model
        let name = (!request.name.isEmpty && request.name != model)
            ? " · \(request.name)" : ""
        let ip = request.ip.isEmpty ? "" : " · \(request.ip)"
        return "\(model)\(name) 请求配对。\n"
            + "\(Self.timeText(request.at)) 发起\(ip) · 5 分钟内有效"
    }

    private static func timeText(_ at: Double) -> String {
        guard at > 0 else { return "" }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: Date(timeIntervalSince1970: at))
    }
}

extension View {
    func approvalDialogs(_ center: ApprovalCenter) -> some View {
        modifier(ApprovalDialogs(center: center))
    }
}
