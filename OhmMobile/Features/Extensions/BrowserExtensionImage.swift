import UIKit

typealias BrowserExtensionImage = UIImage

extension UIImage {
    var extensionIconData: Data? { pngData() }
}
