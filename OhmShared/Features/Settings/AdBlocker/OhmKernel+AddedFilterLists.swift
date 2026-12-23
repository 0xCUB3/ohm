import Foundation

/// Adding filter lists, for the settings and the command line alike.
extension OhmKernel {
    // MARK: - Types

    /// Why a list can't be added, as the person is told.
    struct FilterListFailure: Error {
        let message: String
    }

    private struct AddressCheck: CustomFilterListCheckVisitor {
        func customFilterListReady(_ value: CustomFilterListReady) -> String? { nil }
        func customFilterListRejected(_ value: CustomFilterListRejected) -> String? { value.message }
    }

    // MARK: - Actions

    /// Adds the list at `address`, and answers which list that is: one of the
    /// catalog's, when it has it.
    @discardableResult
    func addFilterList(at address: String) throws(FilterListFailure) -> UUID {
        let refused: String?
        do throws(Rejection) {
            refused = try query(CheckCustomFilterList(url: address)).visit(with: AddressCheck())
        } catch {
            refused = error.explanation
        }
        if let refused { throw FilterListFailure(message: refused) }
        do throws(Rejection) {
            let id = UUID()
            _ = try send(AddCustomFilterList(id: id, url: address))
            let lists = state.filterLists
            return lists.customLists.first { $0.list.id == id || $0.list.url == address }?.list.id
                ?? lists.lists.first { $0.list.source == address || $0.list.mirror == address }?.id ?? id
        } catch {
            throw FilterListFailure(message: error.explanation)
        }
    }

    /// Adds `text` as a list called `name`.
    @discardableResult
    func addFilterList(_ text: String, named name: String) throws(FilterListFailure) -> UUID {
        do throws(Rejection) {
            let id = UUID()
            _ = try send(AddFilterListText(id: id, name: name, text: text))
            return id
        } catch {
            throw FilterListFailure(
                message: error.customFilterListLimitReached.map {
                    String(format: String(localized: SettingsLabel.customFilterListLimitReached.text), Int64($0.limit))
                } ?? error.explanation)
        }
    }
}
