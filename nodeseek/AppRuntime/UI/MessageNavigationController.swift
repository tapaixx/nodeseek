import UIKit

/// 所有 App 自有导航栈共用，保留各页原有的导航栏按钮与转场行为（不注入右上角悬浮对话快捷按钮）。
final class MessageNavigationController: UINavigationController {
    init(rootViewController: UIViewController, messageCenter: AppMessageCenter? = nil) {
        super.init(rootViewController: rootViewController)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
