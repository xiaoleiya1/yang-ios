import UIKit
import SwiftUI

/// YANG 键盘扩展入口（NSExtensionPrincipalClass）。
/// 职责：宿主 SwiftUI 界面、键盘高度约束、把插入/删除/
/// 切键盘/深链动作桥给视图、跟随宿主 App 的键盘外观。
final class KeyboardViewController: UIInputViewController {

    private let settings = KBSettings()
    private var heightConstraint: NSLayoutConstraint?
    private var hosting: UIHostingController<KeyboardView>?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        let actions = KBActions(
            insert: { [weak self] text in
                self?.textDocumentProxy.insertText(text)
            },
            deleteBackward: { [weak self] in
                self?.textDocumentProxy.deleteBackward()
            },
            nextKeyboard: { [weak self] in
                self?.advanceToNextInputMode()
            },
            openURL: { [weak self] urlString in
                self?.openHostApp(urlString)
            },
            setHeight: { [weak self] height in
                self?.applyHeight(CGFloat(height))
            },
            hasFullAccess: hasFullAccess,
            needsSwitchKey: needsInputModeSwitchKey,
            returnLabel: returnKeyLabel)

        let host = UIHostingController(
            rootView: KeyboardView(settings: settings,
                                   actions: actions))
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(
                equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(
                equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(
                equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(
                equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
        hosting = host

        // 高度约束：优先级低于系统约束但足够高，
        // 保证设置面板的高度调节真正生效。
        let constraint = view.heightAnchor.constraint(
            equalToConstant: CGFloat(settings.height))
        constraint.priority = UILayoutPriority(999)
        constraint.isActive = true
        heightConstraint = constraint
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applyHeight(CGFloat(settings.height))
        refreshAppearance()
        refreshActions()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        refreshAppearance()
    }

    /// 完全访问/切键盘键/回车文案每次出现时刷新
    /// （用户可能刚在系统设置里改了完全访问）。
    private func refreshActions() {
        guard let hosting else { return }
        hosting.rootView = KeyboardView(
            settings: settings,
            actions: KBActions(
                insert: { [weak self] text in
                    self?.textDocumentProxy.insertText(text)
                },
                deleteBackward: { [weak self] in
                    self?.textDocumentProxy.deleteBackward()
                },
                nextKeyboard: { [weak self] in
                    self?.advanceToNextInputMode()
                },
                openURL: { [weak self] urlString in
                    self?.openHostApp(urlString)
                },
                setHeight: { [weak self] height in
                    self?.applyHeight(CGFloat(height))
                },
                hasFullAccess: hasFullAccess,
                needsSwitchKey: needsInputModeSwitchKey,
                returnLabel: returnKeyLabel))
    }

    private var returnKeyLabel: String {
        switch textDocumentProxy.returnKeyType {
        case .go: return "前往"
        case .search: return "搜索"
        case .send: return "发送"
        case .done: return "完成"
        case .next: return "下一项"
        case .continue: return "继续"
        case .join: return "加入"
        case .route: return "路线"
        case .emergencyCall: return "呼叫"
        default: return "换行"
        }
    }

    private func applyHeight(_ height: CGFloat) {
        let clamped = min(max(height, 258), 386)
        heightConstraint?.constant = clamped
        view.setNeedsLayout()
    }

    /// 跟随宿主输入框的键盘外观（深/浅），
    /// YangTheme 的动态色据此切换。
    private func refreshAppearance() {
        switch textDocumentProxy.keyboardAppearance {
        case .dark:
            overrideUserInterfaceStyle = .dark
        case .light:
            overrideUserInterfaceStyle = .light
        default:
            overrideUserInterfaceStyle = .unspecified
        }
    }

    /// 键盘扩展没有 UIApplication.shared（扩展 API 禁用），
    /// 打开主 App 深链走响应链 openURL:（键盘扩展通行做法），
    /// 失败再退回 extensionContext.open。
    private func openHostApp(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        var responder: UIResponder? = self
        let selector = NSSelectorFromString("openURL:")
        while let current = responder {
            if current.responds(to: selector),
               current !== self {
                current.perform(selector, with: url)
                return
            }
            responder = current.next
        }
        extensionContext?.open(url, completionHandler: nil)
    }
}
