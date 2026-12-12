import SwiftUI

/// The share sheet's Ohm entry: nothing while the link is handed to Ohm,
/// or a short notice when it could not be.
struct OhmShareView: View {
    // MARK: - Variables

    let model: OhmShareModel

    var body: some View {
        if let notice = model.notice {
            NavigationStack {
                ContentUnavailableView {
                    Label {
                        Text(notice.title)
                    } icon: {
                        Image(systemName: notice.systemImage)
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: model.close)
                    }
                }
            }
        } else {
            Color.clear
        }
    }
}
