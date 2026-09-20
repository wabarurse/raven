import Capacitor
import UIKit

/// The app's bridge view controller: registers the two app-local plugins
/// (Native/) — Capacitor only auto-registers plugins that ship as packages —
/// and keeps the status bar light over the dark UI.
class MainViewController: CAPBridgeViewController {
  override open func capacitorDidLoad() {
    bridge?.registerPluginInstance(TwozeroNativePlugin())
    bridge?.registerPluginInstance(HnoteCanvasPlugin())
  }

  override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
}
