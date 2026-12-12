import SwiftUI

extension BrowserCommandActions {
    var canFind: Bool {
        commandPageSupports(.find)
    }

    func presentFind() {
        commandPage?.presentFind()
    }
}
