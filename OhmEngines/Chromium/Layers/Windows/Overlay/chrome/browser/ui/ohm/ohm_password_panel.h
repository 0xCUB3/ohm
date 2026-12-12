#ifndef CHROME_BROWSER_UI_OHM_OHM_PASSWORD_PANEL_H_
#define CHROME_BROWSER_UI_OHM_OHM_PASSWORD_PANEL_H_

#include <cstdint>
#include <string>

#include "base/functional/callback_forward.h"
#include "base/functional/callback_helpers.h"
#include "chrome/browser/ui/ohm/ohm_core_library.h"

namespace views {
class Widget;
}

namespace ohm {

enum class PasswordAction { kAdd, kEdit, kReveal, kCopy, kNotes, kShowCode, kRemove, kRemoveUnreadable, kMove, kCompareImport };
using LoginSessionLookup = base::RepeatingCallback<uint64_t()>;
using LoginActionDone = base::OnceCallback<void(ohm_status_t)>;

using HttpAuthenticationAnswer = base::OnceCallback<void(bool, std::u16string, std::u16string, bool)>;
base::ScopedClosureRunner ShowHttpAuthenticationPanel(
    views::Widget* parent, const std::u16string& origin, const std::u16string& realm,
    bool secure, bool retry, const std::u16string& saving_space, HttpAuthenticationAnswer answer);

void ShowPasswordPanel(views::Widget* parent,
                       CoreLibrary* core,
                       LoginSessionLookup session,
                       PasswordAction action,
                       std::string selection,
                       LoginActionDone done);

void ShowCardPanel(views::Widget* parent, CoreLibrary* core, LoginSessionLookup session);
void ShowAddressPanel(views::Widget* parent, CoreLibrary* core, LoginSessionLookup session);

base::ScopedClosureRunner ShowImportPasswordComparison(
    views::Widget* parent, CoreLibrary* core, LoginSessionLookup session,
    const engine::Guid& review, int account_row, LoginActionDone done);

// Asks the owner of the active Ohm window to verify a password-file action.
base::ScopedClosureRunner VerifyPasswordFile(views::Widget* parent, const std::u16string& reason,
                                               base::OnceCallback<void(bool)> done);

bool HasProtectedPasswordClipboard();
void ClearProtectedPasswordClipboard();

}  // namespace ohm

#endif  // CHROME_BROWSER_UI_OHM_OHM_PASSWORD_PANEL_H_
