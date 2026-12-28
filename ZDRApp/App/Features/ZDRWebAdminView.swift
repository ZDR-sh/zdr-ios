import SafariServices
import SwiftUI

/// Web admin console presentation. The native legacy admin console was removed;
/// owner/admin accounts open the web control plane at `https://zdr.sh/admin`.
enum ZDRWebAdmin {
    static let consoleURL = URL(string: "https://zdr.sh/admin")!
}

struct ZDRWebAdminView: UIViewControllerRepresentable {
    let url: URL

    init(url: URL = ZDRWebAdmin.consoleURL) {
        self.url = url
    }

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let configuration = SFSafariViewController.Configuration()
        configuration.entersReaderIfAvailable = false
        let controller = SFSafariViewController(url: url, configuration: configuration)
        return controller
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}
