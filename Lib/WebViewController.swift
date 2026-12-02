import HotwireNative
import UIKit

final class WebViewController: HotwireWebViewController, UIGestureRecognizerDelegate {
  weak var navigator: Navigator?
  weak var externalSession: ExternalWebSession? // 所属的外部 Session（弱引用，用于出栈时回通知）
  var isExternal = false  // 是否由外部 Session 打开

  init(url: URL, navigator: Navigator? = nil) {
    self.navigator = navigator
    super.init(url: url)
  }

  @MainActor required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func loadView() {
    view = TouchForwardingView()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    restoreInteractivePopGestureIfNeeded()
  }

  // 主栈隐藏导航栏后系统会禁用侧滑返回手势，需要手动恢复（modal 栈导航栏可见，无需处理）
  private func restoreInteractivePopGestureIfNeeded() {
    guard navigationController !== navigator?.modalRootViewController else { return }
    navigationController?.interactivePopGestureRecognizer?.isEnabled = true
    navigationController?.interactivePopGestureRecognizer?.delegate = self
  }

  func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    // 栈底不响应侧滑，避免手势进行中卡死
    guard gestureRecognizer === navigationController?.interactivePopGestureRecognizer else { return true }
    return navigationController?.viewControllers.count ?? 0 > 1
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()

    disableEdgeEffectTouches(in: view)
  }
  
  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    disableEdgeEffectTouches(in: view)
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    addModalCloseButtonIfNeeded()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)

    if initialVisitableURL.path == "/bluetooth/menus",
       let navigator,
       let underlyingViewController = navigator.rootViewController.topViewController as? WebViewController {
      if underlyingViewController.isExternal {
        navigator.externalSession.session.reload()
      } else {
        navigator.session.reload()
      }
    }
  }

  override func didMove(toParent parent: UIViewController?) {
    super.didMove(toParent: parent)
    // parent == nil 说明被 pop / 移出了导航栈
    guard parent == nil, isExternal else { return }
    // 延迟一拍再判断，避免 replace 场景下新页面还没入栈导致误判
    DispatchQueue.main.async { [weak self] in
      self?.notifyExternalPageRemoved()
    }
  }

  private func notifyExternalPageRemoved() {
    guard let navigator else { return }
    let stack = navigator.activeNavigationController.viewControllers
    let stillHasExternal = stack.contains { ($0 as? WebViewController)?.isExternal == true }
    if !stillHasExternal {
      externalSession?.markIdle()
    }
  }

  // 以 modal 呈现的页面：右上角放「关闭」，替代 submit
  private func addModalCloseButtonIfNeeded() {
    guard let navigator, navigationController === navigator.modalRootViewController else { return }

    navigationItem.rightBarButtonItem = UIBarButtonItem(
      barButtonSystemItem: .close,
      target: self,
      action: #selector(closeModal)
    )
  }

  private func disableEdgeEffectTouches(in view: UIView) {
    if view.isSystemScrollEdgeEffectView, view.isUserInteractionEnabled {
      view.isUserInteractionEnabled = false
    }

    for subview in view.subviews {
      disableEdgeEffectTouches(in: subview)
    }
  }

  @objc private func closeModal() {
    navigationController?.dismiss(animated: true)
  }
}

/// iOS 26 的 ScrollEdgeEffect 内部视图可能在 modal 转场完成后才插入。
/// 布局时扫描可能早于插入时机，因此在命中测试时兜底禁用，确保第一次弹出也不会形成点击死区。
private final class TouchForwardingView: UIView {
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    var hitView = super.hitTest(point, with: event)
    var disabledViews = Set<ObjectIdentifier>()

    while let currentHitView = hitView,
          let edgeEffectView = currentHitView.systemScrollEdgeEffectAncestor,
          !disabledViews.contains(ObjectIdentifier(edgeEffectView)) {
      edgeEffectView.isUserInteractionEnabled = false
      disabledViews.insert(ObjectIdentifier(edgeEffectView))
      hitView = super.hitTest(point, with: event)
    }

    return hitView
  }
}

private extension UIView {
  var isSystemScrollEdgeEffectView: Bool {
    guard !(self is TouchForwardingView) else { return false }
    return String(describing: type(of: self)).contains("ScrollEdgeEffect")
  }

  var systemScrollEdgeEffectAncestor: UIView? {
    sequence(first: self) { $0.superview }.first { $0.isSystemScrollEdgeEffectView }
  }
}
