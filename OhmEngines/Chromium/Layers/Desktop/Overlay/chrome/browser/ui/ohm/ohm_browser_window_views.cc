// Ohm's BrowserWindow where Chromium draws the interface (Windows, and
// Linux next): mostly inert, as on the Mac, since Ohm's interface owns the
// chrome; window-level queries answer against the Ohm window's widget,
// which every Browser showing pages in that window shares.

#include <algorithm>
#include <type_traits>

#include "base/functional/bind.h"
#include "base/strings/string_util.h"
#include "base/task/single_thread_task_runner.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/themes/theme_service.h"
#include "chrome/browser/ui/autofill/autofill_bubble_handler.h"
#include "chrome/browser/ui/autofill/save_address_bubble_controller.h"
#include "chrome/browser/ui/autofill/update_address_bubble_controller.h"
#include "chrome/browser/ui/browser.h"
#include "chrome/browser/ui/browser_window/public/browser_window_features.h"
#include "chrome/browser/ui/ohm/ohm_browser_window.h"
#include "chrome/browser/ui/ohm/ohm_chrome_hooks.h"
#include "chrome/browser/ui/ohm/ohm_desktop_frame.h"
#include "chrome/browser/ui/ohm/ohm_desktop_host.h"
#include "chrome/browser/ui/ohm/ohm_engine_binding.h"
#include "chrome/browser/ui/ohm/ohm_engine_page.h"
#include "chrome/browser/ui/exclusive_access/exclusive_access_bubble.h"
#include "chrome/browser/ui/exclusive_access/exclusive_access_bubble_type.h"
#include "chrome/browser/ui/exclusive_access/exclusive_access_manager.h"
#include "chrome/browser/ui/exclusive_access/fullscreen_controller.h"
#include "chrome/browser/ui/tabs/tab_strip_model.h"
#include "chrome/browser/ui/unload_controller.h"
#include "chrome/browser/ui/views/bubble_anchor_util_views.h"
#include "components/input/native_web_keyboard_event.h"
#include "components/web_modal/modal_dialog_host.h"
#include "content/public/browser/keyboard_event_processing_result.h"
#include "content/public/browser/render_widget_host.h"
#include "content/public/browser/render_widget_host_view.h"
#include "content/public/browser/web_contents.h"
#include "ui/base/emoji/emoji_panel_helper.h"
#include "ui/base/mojom/window_show_state.mojom.h"
#include "ui/color/color_provider_manager.h"
#include "ui/events/keycodes/keyboard_codes.h"
#include "ui/gfx/range/range.h"
#include "ui/native_theme/native_theme.h"
#include "ui/views/widget/widget.h"
#include "ui/views/widget/widget_delegate.h"

static_assert(!std::is_abstract_v<OhmBrowserWindow>);

namespace {

using ohm::UnavailableFeature;

views::Widget* WidgetFor(const Browser* browser) {
  return ohm::DesktopHost::Get().WidgetForBrowser(browser);
}

views::Widget* FullscreenWidgetFor(const Browser* browser) {
  if (auto* frame = ohm::DesktopHost::Get().FrameForPageFullscreen(browser)) return frame->widget();
  return WidgetFor(browser);
}

void Unavailable(UnavailableFeature feature, content::WebContents* contents = nullptr) {
  ohm::DesktopHost::Get().ShowUnavailable(feature, contents);
}

class OhmAutofillBubbleHandler final : public autofill::AutofillBubbleHandler {
 public:
  autofill::AutofillBubbleBase* ShowSaveCreditCardBubble(content::WebContents* contents,
                                                         autofill::SaveCardBubbleController*,
                                                         bool) override {
    return Refuse(UnavailableFeature::kPaymentAutofill, contents);
  }
  autofill::AutofillBubbleBase* ShowIbanBubble(content::WebContents* contents,
                                               autofill::IbanBubbleController*,
                                               bool,
                                               autofill::IbanBubbleType) override {
    return Refuse(UnavailableFeature::kPaymentAutofill, contents);
  }
  autofill::AutofillBubbleBase* ShowOfferNotificationBubble(content::WebContents* contents,
                                                            autofill::OfferNotificationBubbleController*,
                                                            bool) override {
    return Refuse(UnavailableFeature::kAutofill, contents);
  }
  autofill::AutofillBubbleBase* ShowSaveAutofillAiDataBubble(content::WebContents* contents,
                                                             autofill::AutofillAiImportDataController*) override {
    return Refuse(UnavailableFeature::kAutofillAI, contents);
  }
  autofill::AutofillBubbleBase* ShowAutofillAiLocalSaveNotification(
      content::WebContents* contents,
      autofill::AutofillAiImportDataController*) override {
    return Refuse(UnavailableFeature::kAutofillAI, contents);
  }
  autofill::AutofillBubbleBase* ShowSaveAddressProfileBubble(
      content::WebContents* contents,
      std::unique_ptr<autofill::SaveAddressBubbleController>,
      bool) override {
    return Refuse(UnavailableFeature::kAddressAutofill, contents);
  }
#if BUILDFLAG(ENABLE_DICE_SUPPORT)
  autofill::AutofillBubbleBase* ShowAddressSignInPromo(content::WebContents* contents,
                                                       const autofill::AutofillProfile&) override {
    return Refuse(UnavailableFeature::kAddressAutofill, contents);
  }
#endif
  autofill::AutofillBubbleBase* ShowUpdateAddressProfileBubble(
      content::WebContents* contents,
      std::unique_ptr<autofill::UpdateAddressBubbleController>,
      bool) override {
    return Refuse(UnavailableFeature::kAddressAutofill, contents);
  }
  autofill::AutofillBubbleBase* ShowFilledCardInformationBubble(
      content::WebContents* contents,
      autofill::FilledCardInformationBubbleController*,
      bool) override {
    return Refuse(UnavailableFeature::kPaymentAutofill, contents);
  }
  autofill::AutofillBubbleBase* ShowVirtualCardEnrollBubble(content::WebContents* contents,
                                                            autofill::VirtualCardEnrollBubbleController*,
                                                            bool) override {
    return Refuse(UnavailableFeature::kPaymentAutofill, contents);
  }
  autofill::AutofillBubbleBase* ShowVirtualCardEnrollConfirmationBubble(
      content::WebContents* contents,
      autofill::VirtualCardEnrollBubbleController*) override {
    return Refuse(UnavailableFeature::kPaymentAutofill, contents);
  }
  autofill::AutofillBubbleBase* ShowMandatoryReauthBubble(content::WebContents* contents,
                                                          autofill::MandatoryReauthBubbleController*,
                                                          bool,
                                                          autofill::MandatoryReauthBubbleType) override {
    return Refuse(UnavailableFeature::kAutofill, contents);
  }
  autofill::AutofillBubbleBase* ShowSaveCardConfirmationBubble(content::WebContents* contents,
                                                               autofill::SaveCardBubbleController*) override {
    return Refuse(UnavailableFeature::kPaymentAutofill, contents);
  }
  autofill::AutofillBubbleBase* ShowSaveIbanConfirmationBubble(content::WebContents* contents,
                                                               autofill::IbanBubbleController*) override {
    return Refuse(UnavailableFeature::kPaymentAutofill, contents);
  }
  autofill::AutofillBubbleBase* ShowOmniboxAutofillBubble(content::WebContents* contents,
                                                          autofill::OmniboxAutofillBubbleController*) override {
    return Refuse(UnavailableFeature::kAutofill, contents);
  }
  autofill::AutofillBubbleBase* ShowPaymentsChurnedUsersBubble(content::WebContents* contents,
                                                               autofill::PaymentsChurnedUsersBubbleController*,
                                                               bool) override {
    return Refuse(UnavailableFeature::kPaymentAutofill, contents);
  }
  autofill::AutofillBubbleBase* ShowPaymentsChurnedUsersConfirmationBubble(
      content::WebContents* contents,
      autofill::PaymentsChurnedUsersBubbleController*) override {
    return Refuse(UnavailableFeature::kPaymentAutofill, contents);
  }
  autofill::AutofillBubbleBase* ShowWalletReminderNoticeBubble(content::WebContents* contents,
                                                               autofill::WalletReminderNoticeBubbleController*,
                                                               bool) override {
    return Refuse(UnavailableFeature::kPaymentAutofill, contents);
  }

 private:
  static autofill::AutofillBubbleBase* Refuse(UnavailableFeature feature, content::WebContents* contents) {
    Unavailable(feature, contents);
    return nullptr;
  }
};

}  // namespace

// --- OhmFindBar: Ohm's interface draws find; Chromium only needs one. -----

FindBarController* OhmFindBar::GetFindBarController() const {
  return controller_;
}
void OhmFindBar::SetFindBarController(FindBarController* find_bar_controller) {
  controller_ = find_bar_controller;
}
void OhmFindBar::Show(bool animate, bool focus) {}
void OhmFindBar::Hide(bool animate) {}
void OhmFindBar::SetFocusAndSelection() {}
void OhmFindBar::ClearResults(const find_in_page::FindNotificationDetails& results) {}
void OhmFindBar::StopAnimation() {}
void OhmFindBar::MoveWindowIfNecessary() {}
void OhmFindBar::SetFindTextAndSelectedRange(const std::u16string& find_text, const gfx::Range& selected_range) {}
std::u16string_view OhmFindBar::GetFindText() const {
  return {};
}
gfx::Range OhmFindBar::GetSelectedRange() const {
  return {};
}
void OhmFindBar::UpdateUIForFindResult(const find_in_page::FindNotificationDetails& result,
                                         const std::u16string& find_text) {}
void OhmFindBar::AudibleAlert() {}
bool OhmFindBar::IsFindBarVisible() const {
  return false;
}
void OhmFindBar::RestoreSavedFocus() {}
bool OhmFindBar::HasGlobalFindPasteboard() const {
  return false;
}
void OhmFindBar::UpdateFindBarForChangedWebContents() {}
bool OhmFindBar::CanPopulateFromSelectedText() {
  return false;
}
const FindBarTesting* OhmFindBar::GetFindBarTesting() const {
  return nullptr;
}
bool OhmFindBar::HasFocus() const {
  return false;
}
void OhmFindBar::CloseOverlappingBubbles() {}
views::Widget* OhmFindBar::GetHostWidget() {
  return nullptr;
}

// --- OhmLocationBar: Ohm's address field is the interface's. ------------

void OhmLocationBar::FocusLocation(bool is_user_initiated, bool clear_focus_if_failed) {}
void OhmLocationBar::FocusSearch() {}
void OhmLocationBar::AnnounceAlert(const std::u16string& announcement) {}
void OhmLocationBar::UpdateFocusBehavior(bool toolbar_visible) {}
void OhmLocationBar::UpdateContentSettingsIcons() {
  // Chromium asks the Browser's location bar, which in its own window speaks
  // for the active tab. Every page a Ohm window shows lives in its Browser, and the
  // one Ohm shows need not be the tab Chromium calls active, so each page
  // checks its own site state; a page whose state did not change reports
  // nothing.
  TabStripModel* tabs = browser_->tab_strip_model();
  for (int index = 0; index < tabs->count(); ++index) {
    ohm::UpdateSiteIndicators(tabs->GetWebContentsAt(index));
  }
}
void OhmLocationBar::SaveStateToContents(content::WebContents* contents) {}
void OhmLocationBar::Revert() {}
OmniboxView* OhmLocationBar::GetOmniboxView() {
  return nullptr;
}
OmniboxPopupView* OhmLocationBar::GetOmniboxPopupView() {
  return nullptr;
}
OmniboxController* OhmLocationBar::GetOmniboxController() {
  return nullptr;
}
bool OhmLocationBar::ShouldCloseOmniboxPopup(ui::MouseEvent* event) {
  return false;
}
content::WebContents* OhmLocationBar::GetWebContents() {
  return nullptr;
}
LocationBarModel* OhmLocationBar::GetLocationBarModel() {
  return nullptr;
}
std::optional<bubble_anchor_util::AnchorConfiguration> OhmLocationBar::GetChipAnchor() {
  return {};
}
ChipController* OhmLocationBar::GetChipController() {
  return nullptr;
}
void OhmLocationBar::OnChanged() {}
void OhmLocationBar::UpdateWithoutTabRestore() {}
ui::TrackedElement* OhmLocationBar::GetAnchorOrNull() {
  return nullptr;
}
Browser* OhmLocationBar::GetBrowser() {
  return browser_;
}
Profile* OhmLocationBar::GetProfile() {
  return browser_ ? browser_->GetProfile() : nullptr;
}
bool OhmLocationBar::IsInitialized() const {
  return false;
}
bool OhmLocationBar::IsVisible() const {
  return false;
}
bool OhmLocationBar::IsDrawn() const {
  return false;
}
bool OhmLocationBar::IsFullscreen() const {
  return false;
}
bool OhmLocationBar::IsEditingOrEmpty() const {
  return false;
}
bool OhmLocationBar::IsMouseHovered() const {
  return false;
}
bool OhmLocationBar::IsFocusWithin() const {
  return false;
}
void OhmLocationBar::InvalidateLayout() {}
gfx::Rect OhmLocationBar::Bounds() const {
  return {};
}
gfx::Rect OhmLocationBar::BoundsInScreen() const {
  return {};
}
gfx::Size OhmLocationBar::MinimumSize() const {
  return {};
}
gfx::Size OhmLocationBar::PreferredSize() const {
  return {};
}
void OhmLocationBar::Update(content::WebContents* contents) {}
void OhmLocationBar::ResetTabState(content::WebContents* contents) {}
bool OhmLocationBar::HasSecurityStateChanged() {
  return false;
}
LocationBarTesting* OhmLocationBar::GetLocationBarForTesting() {
  return nullptr;
}

// --- OhmExclusiveAccessContext --------------------------------------------

OhmExclusiveAccessContext::OhmExclusiveAccessContext(Browser* browser) : browser_(browser) {}

OhmExclusiveAccessContext::~OhmExclusiveAccessContext() {
  HideFullscreenDisclosure(ExclusiveAccessBubbleHideReason::kInterrupted);
  EndContentFullscreen();
}

Profile* OhmExclusiveAccessContext::GetProfile() {
  return browser_->GetProfile();
}

bool OhmExclusiveAccessContext::IsFullscreen() const {
  views::Widget* widget = FullscreenWidgetFor(browser_);
  return widget && widget->IsFullscreen();
}

void OhmExclusiveAccessContext::EnterFullscreen(const url::Origin& origin,
                                                  ExclusiveAccessBubbleType bubble_type,
                                                  FullscreenTabParams fullscreen_tab_params) {
  auto* controller = ExclusiveAccessManager::From(browser_)->fullscreen_controller();
  auto* frame = ohm::DesktopHost::Get().FrameForPageFullscreen(browser_);
  // A tab may only enter fullscreen in the frame presenting that tab.
  if (controller->exclusive_access_tab() && !frame) return;
  views::Widget* widget = frame ? frame->widget() : WidgetFor(browser_);
  if (widget && !widget->IsFullscreen()) {
    widget->SetFullscreen(true, fullscreen_tab_params.display_id);
    WindowFullscreenChanged(true);
  }
}

void OhmExclusiveAccessContext::ExitFullscreen() {
  if (views::Widget* widget = FullscreenWidgetFor(browser_); widget && widget->IsFullscreen()) {
    widget->SetFullscreen(false);
    WindowFullscreenChanged(false);
  }
  HideFullscreenDisclosure(ExclusiveAccessBubbleHideReason::kInterrupted);
  EndContentFullscreen();
}

void OhmExclusiveAccessContext::WindowFullscreenChanged(bool entered) {
  ExclusiveAccessManager::From(browser_)->fullscreen_controller()->WindowFullscreenStateChanged();
  if (!entered) EndContentFullscreen();
}

void OhmExclusiveAccessContext::UpdateUIForTabFullscreen() {
  FullscreenController* controller = ExclusiveAccessManager::From(browser_)->fullscreen_controller();
  if (content::WebContents* contents = controller->exclusive_access_tab()) {
    auto& host = ohm::DesktopHost::Get();
    auto* frame = host.FrameShowing(contents);
    auto* page = ohm::EngineBinding::Get().PageFor(contents);
    if (frame && page) {
      content_fullscreen_ = contents->GetWeakPtr();
      frame->BeginPageFullscreen(browser_, contents, base::ToLowerASCII(page->key()));
      ohm::ReportContentFullscreen(contents, true);
    } else {
      // The connector can disappear after the entry check. Wait for the
      // controller to record the previous window state before cancelling.
      base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(
          FROM_HERE,
          base::BindOnce([](base::WeakPtr<FullscreenController> controller,
                            base::WeakPtr<content::WebContents> contents) {
            if (!controller || !contents || controller->exclusive_access_tab() != contents.get()) return;
            if (controller->IsFullscreenForBrowser()) {
              controller->ExitFullscreenModeForTab(contents.get());
              return;
            }
            controller->WindowFullscreenStateChanged();
            // No widget was resized to tell the renderer about the exit.
            if (auto* view = contents ? contents->GetRenderWidgetHostView() : nullptr) {
              view->GetRenderWidgetHost()->SynchronizeVisualProperties();
            }
          }, controller->GetWeakPtr(), contents->GetWeakPtr()));
    }
    return;
  }
  if (content_fullscreen_) page_left_fullscreen_window_ = base::TimeTicks::Now();
  EndContentFullscreen();
}

void OhmExclusiveAccessContext::EndContentFullscreen() {
  content::WebContents* contents = content_fullscreen_.get();
  content_fullscreen_.reset();
  if (auto* frame = ohm::DesktopHost::Get().FrameForPageFullscreen(browser_)) frame->EndPageFullscreen();
  if (contents) ohm::ReportContentFullscreen(contents, false);
}

void OhmExclusiveAccessContext::UpdateExclusiveAccessBubble(const ExclusiveAccessBubbleParams& params,
                                                              ExclusiveAccessBubbleHideCallback first_hide_callback) {
  const bool closes = (!params.has_download && params.type == EXCLUSIVE_ACCESS_BUBBLE_TYPE_NONE) ||
                      exclusive_access_bubble::IsExclusiveAccessModeBrowserFullscreen(params.type);
  if (closes) {
    if (first_hide_callback) std::move(first_hide_callback).Run(ExclusiveAccessBubbleHideReason::kNotShown);
    HideFullscreenDisclosure(ExclusiveAccessBubbleHideReason::kInterrupted);
    return;
  }
  ShowFullscreenDisclosure(params.origin, std::move(first_hide_callback));
}

bool OhmExclusiveAccessContext::IsExclusiveAccessBubbleDisplayed() const {
  return exclusive_access_bubble_visible_;
}

void OhmExclusiveAccessContext::OnExclusiveAccessUserInput() {}

content::WebContents* OhmExclusiveAccessContext::GetWebContentsForExclusiveAccess() {
  auto& host = ohm::DesktopHost::Get();
  if (auto* frame = host.FrameForPageFullscreen(browser_)) return frame->fullscreen_contents();

  // In Split View and Peek, the focused embed can differ from the Browser's active tab.
  auto* tabs = browser_->tab_strip_model();
  for (int index = 0; index < tabs->count(); ++index) {
    auto* contents = tabs->GetWebContentsAt(index);
    if (!contents->ContainsOrIsFocusedWebContents()) continue;
    auto* frame = host.FrameShowing(contents);
    if (frame && !frame->fullscreen_browser() && ohm::EngineBinding::Get().PageFor(contents)) return contents;
  }
  return nullptr;
}

bool OhmExclusiveAccessContext::CanUserEnterFullscreen() const {
  return true;
}

bool OhmExclusiveAccessContext::CanUserExitFullscreen() const {
  // A page leaving its fullscreen briefly leaves the window, so a tapped
  // Escape's release can read as held; the guard keeps the window's own.
  return base::TimeTicks::Now() - page_left_fullscreen_window_ > base::Milliseconds(2000);
}

// The interface draws the Mac's disclosure panel in the embedding frame.
void OhmExclusiveAccessContext::ShowFullscreenDisclosure(const url::Origin& origin,
                                                           ExclusiveAccessBubbleHideCallback first_hide_callback) {
  auto* frame = ohm::DesktopHost::Get().FrameForPageFullscreen(browser_);
  if (!frame) {
    if (first_hide_callback) std::move(first_hide_callback).Run(ExclusiveAccessBubbleHideReason::kNotShown);
    return;
  }
  HideFullscreenDisclosure(ExclusiveAccessBubbleHideReason::kInterrupted);
  fullscreen_disclosure_hide_callback_ = std::move(first_hide_callback);
  exclusive_access_bubble_visible_ = true;
  frame->SetFullscreenDisclosure(origin.opaque() ? "Ohm Browser" : origin.Serialize());
  fullscreen_disclosure_timer_.Start(
      FROM_HERE, ExclusiveAccessBubble::kShowTime,
      base::BindOnce(&OhmExclusiveAccessContext::HideFullscreenDisclosure, base::Unretained(this),
                     ExclusiveAccessBubbleHideReason::kTimeout));
}

void OhmExclusiveAccessContext::HideFullscreenDisclosure(ExclusiveAccessBubbleHideReason reason) {
  fullscreen_disclosure_timer_.Stop();
  if (exclusive_access_bubble_visible_) {
    if (auto* frame = ohm::DesktopHost::Get().FrameForPageFullscreen(browser_)) {
      frame->SetFullscreenDisclosure(std::nullopt);
    }
  }
  exclusive_access_bubble_visible_ = false;
  if (fullscreen_disclosure_hide_callback_) std::move(fullscreen_disclosure_hide_callback_).Run(reason);
}

// --- OhmModalDialogHost ---------------------------------------------------

OhmModalDialogHost::~OhmModalDialogHost() {
  for (auto& observer : observers_) observer.OnHostDestroying();
}

gfx::NativeView OhmModalDialogHost::GetHostView() const {
  views::Widget* widget = WidgetFor(browser_);
  return widget ? widget->GetNativeView() : gfx::NativeView();
}

gfx::Point OhmModalDialogHost::GetDialogPosition(const gfx::Size& size) {
  views::Widget* widget = WidgetFor(browser_);
  const int width = widget ? widget->GetClientAreaBoundsInScreen().width() : 1280;
  return gfx::Point(std::max(0, (width - size.width()) / 2), 64);
}

gfx::Size OhmModalDialogHost::GetMaximumDialogSize() {
  views::Widget* widget = WidgetFor(browser_);
  return widget ? widget->GetClientAreaBoundsInScreen().size() : gfx::Size(1200, 760);
}

void OhmModalDialogHost::AddObserver(web_modal::ModalDialogHostObserver* observer) {
  observers_.AddObserver(observer);
}

void OhmModalDialogHost::RemoveObserver(web_modal::ModalDialogHostObserver* observer) {
  observers_.RemoveObserver(observer);
}

// --- OhmBrowserWindow -----------------------------------------------------

OhmBrowserWindow::OhmBrowserWindow(Browser* browser)
    : browser_(browser), modal_dialog_host_(browser), exclusive_access_context_(browser), location_bar_(browser) {
  ohm::OnBrowserWindowCreated(browser);
}

OhmBrowserWindow::~OhmBrowserWindow() {
  // As Chromium's own windows do, the Browser's features go before the window.
  browser_->GetFeatures().TearDownPreBrowserWindowDestruction();
  ohm::OnBrowserWindowDestroyed(browser_);
}

bool OhmBrowserWindow::IsActive() const {
  views::Widget* widget = WidgetFor(browser_);
  return widget && widget->IsActive();
}

bool OhmBrowserWindow::IsMaximized() const {
  views::Widget* widget = WidgetFor(browser_);
  return widget && widget->IsMaximized();
}

bool OhmBrowserWindow::IsMinimized() const {
  views::Widget* widget = WidgetFor(browser_);
  return widget && widget->IsMinimized();
}

bool OhmBrowserWindow::IsFullscreen() const {
  views::Widget* widget = WidgetFor(browser_);
  return widget && widget->IsFullscreen();
}

gfx::NativeWindow OhmBrowserWindow::GetNativeWindow() const {
  views::Widget* widget = WidgetFor(browser_);
  return widget ? widget->GetNativeWindow() : gfx::NativeWindow();
}

gfx::Rect OhmBrowserWindow::GetRestoredBounds() const {
  views::Widget* widget = WidgetFor(browser_);
  return widget ? widget->GetRestoredBounds() : GetBounds();
}

ui::mojom::WindowShowState OhmBrowserWindow::GetRestoredState() const {
  return IsMaximized() ? ui::mojom::WindowShowState::kMaximized : ui::mojom::WindowShowState::kNormal;
}

gfx::Rect OhmBrowserWindow::GetBounds() const {
  views::Widget* widget = WidgetFor(browser_);
  return widget ? widget->GetWindowBoundsInScreen() : gfx::Rect(0, 0, 1280, 820);
}

void OhmBrowserWindow::Show() {
  ohm::EnsureOhmUIStarted(browser_);
  ohm::OnEngineWindowShown(browser_, true);
}

void OhmBrowserWindow::Hide() {
  if (views::Widget* widget = WidgetFor(browser_); widget && ohm::OwnsWindow(browser_)) widget->Hide();
}

bool OhmBrowserWindow::IsVisible() const {
  views::Widget* widget = WidgetFor(browser_);
  return widget && widget->IsVisible();
}

void OhmBrowserWindow::ShowInactive() {
  ohm::OnEngineWindowShown(browser_, false);
  if (views::Widget* widget = WidgetFor(browser_)) widget->ShowInactive();
}

void OhmBrowserWindow::Close() {
  // The BrowserView close protocol, minus the OS window: beforeunload gets a
  // veto, tabs close, and the empty Browser schedules its own deletion.
  UnloadController::From(browser_)->OnWindowClosing();
}

void OhmBrowserWindow::Activate() {
  if (ohm::ReturnFromPictureInPicture(browser_->tab_strip_model()->GetActiveWebContents())) return;
  if (views::Widget* widget = WidgetFor(browser_)) widget->Activate();
}

void OhmBrowserWindow::Deactivate() {}

void OhmBrowserWindow::Maximize() {
  if (views::Widget* widget = WidgetFor(browser_); widget && ohm::OwnsWindow(browser_)) widget->Maximize();
}

void OhmBrowserWindow::Minimize() {
  if (views::Widget* widget = WidgetFor(browser_); widget && ohm::OwnsWindow(browser_)) widget->Minimize();
}

void OhmBrowserWindow::Restore() {
  if (views::Widget* widget = WidgetFor(browser_); widget && ohm::OwnsWindow(browser_)) widget->Restore();
}

void OhmBrowserWindow::SetBounds(const gfx::Rect& bounds) {
  views::Widget* widget = WidgetFor(browser_);
  if (!widget || IsFullscreen() || !ohm::OwnsWindow(browser_)) return;
  widget->SetBounds(bounds);
}

void OhmBrowserWindow::FlashFrame(bool flash) {
  if (views::Widget* widget = WidgetFor(browser_)) widget->FlashFrame(flash);
}

ui::ZOrderLevel OhmBrowserWindow::GetZOrderLevel() const {
  return ui::ZOrderLevel::kNormal;
}

void OhmBrowserWindow::SetZOrderLevel(ui::ZOrderLevel order) {}

bool OhmBrowserWindow::IsOnCurrentWorkspace() const {
  return true;
}

bool OhmBrowserWindow::IsVisibleOnScreen() const {
  views::Widget* widget = WidgetFor(browser_);
  return widget && widget->IsVisibleOnScreen();
}

void OhmBrowserWindow::SetTopControlsShownRatio(content::WebContents* web_contents, float ratio) {}

bool OhmBrowserWindow::DoBrowserControlsShrinkRendererSize(const content::WebContents* contents) const {
  return false;
}

ui::NativeTheme* OhmBrowserWindow::GetNativeTheme() {
  return ui::NativeTheme::GetInstanceForNativeUi();
}

const ui::ThemeProvider* OhmBrowserWindow::GetThemeProvider() const {
  return &ThemeService::GetThemeProviderForProfile(browser_->GetProfile());
}

const ui::ColorProvider* OhmBrowserWindow::GetColorProvider() const {
  return ui::ColorProviderManager::Get().GetColorProviderFor(
      ui::NativeTheme::GetInstanceForNativeUi()->GetColorProviderKey(nullptr, false));
}

int OhmBrowserWindow::GetTopControlsHeight() const {
  return 0;
}

void OhmBrowserWindow::SetTopControlsGestureScrollInProgress(bool in_progress) {}

std::vector<StatusBubble*> OhmBrowserWindow::GetStatusBubbles() {
  return {};
}

void OhmBrowserWindow::UpdateTitleBar() {}

void OhmBrowserWindow::UpdateLoadingAnimations(bool is_visible) {}

void OhmBrowserWindow::OnActiveTabChanged(content::WebContents* old_contents,
                                            content::WebContents* new_contents,
                                            int index,
                                            int reason) {}

void OhmBrowserWindow::OnTabDetached(content::WebContents* contents, bool was_active) {}

gfx::Size OhmBrowserWindow::GetContentsSize() const {
  return {};
}

void OhmBrowserWindow::SetContentsSize(const gfx::Size& size) {}

autofill::AutofillBubbleHandler* OhmBrowserWindow::GetAutofillBubbleHandler() {
  static OhmAutofillBubbleHandler* handler = new OhmAutofillBubbleHandler();
  return handler;
}

LocationBar* OhmBrowserWindow::GetLocationBar() const {
  return const_cast<OhmLocationBar*>(&location_bar_);
}

ui::AcceleratorProvider* OhmBrowserWindow::GetAcceleratorProvider() {
  return nullptr;
}

PinnedToolbarActions* OhmBrowserWindow::GetPinnedToolbarActions() {
  return nullptr;
}

void OhmBrowserWindow::SetFocusToLocationBar(bool is_user_initiated) {
  ohm::DesktopHost::Get().FocusLocation(browser_);
}

void OhmBrowserWindow::UpdateReloadStopState(bool is_loading, bool force) {}
void OhmBrowserWindow::UpdateToolbar(content::WebContents* contents) {}
bool OhmBrowserWindow::UpdateToolbarSecurityState() {
  return false;
}
void OhmBrowserWindow::UpdateCustomTabBarVisibility(bool visible, bool animate) {}
void OhmBrowserWindow::ResetToolbarTabState(content::WebContents* contents) {}
void OhmBrowserWindow::FocusToolbar() {}
void OhmBrowserWindow::ToolbarSizeChanged(bool is_animating) {}
void OhmBrowserWindow::TabDraggingStatusChanged(bool is_dragging) {}
void OhmBrowserWindow::LinkOpeningFromGesture(WindowOpenDisposition disposition) {}
void OhmBrowserWindow::FocusAppMenu() {}
bool OhmBrowserWindow::IsTabStripEditable() const {
  return true;
}
void OhmBrowserWindow::DisableTabStripEditingForTesting() {}
bool OhmBrowserWindow::IsToolbarVisible() const {
  return false;
}
bool OhmBrowserWindow::IsToolbarShowing() const {
  return false;
}
bool OhmBrowserWindow::IsLocationBarVisible() const {
  return false;
}
void OhmBrowserWindow::ShowUpdateChromeDialog() {}

void OhmBrowserWindow::ShowIntentPickerBubble(std::vector<apps::IntentPickerAppInfo> app_info,
                                                bool show_stay_in_chrome,
                                                bool show_remember_selection,
                                                apps::IntentPickerBubbleType bubble_type,
                                                const std::optional<url::Origin>& initiating_origin,
                                                IntentPickerResponse callback) {
  // TODO(ohm): the interface offers the apps; until then links stay in Ohm.
  std::move(callback).Run(std::string(), apps::PickerEntryType::kUnknown,
                          apps::IntentPickerCloseReason::STAY_IN_CHROME, false);
}

void OhmBrowserWindow::ShowBookmarkBubble(const GURL& url, bool already_bookmarked) {}

ShowTranslateBubbleResult OhmBrowserWindow::ShowTranslateBubble(content::WebContents* contents,
                                                                  translate::TranslateStep step,
                                                                  const std::string& source_language,
                                                                  const std::string& target_language,
                                                                  translate::TranslateErrors error_type,
                                                                  bool is_user_gesture) {
  if (contents) Unavailable(UnavailableFeature::kTranslation, contents);
  return {};
}

DownloadBubbleUIController* OhmBrowserWindow::GetDownloadBubbleUIController() {
  return nullptr;
}

// TODO(ohm): the core asks about downloads in progress before a quit.
void OhmBrowserWindow::ConfirmBrowserCloseWithPendingDownloads(int download_count,
                                                                 DownloadCloseType dialog_type,
                                                                 base::OnceCallback<void(bool)> callback) {
  std::move(callback).Run(true);
}

void OhmBrowserWindow::ShowAppMenu() {}
void OhmBrowserWindow::PreHandleDragUpdate(const content::DropData& drop_data, const gfx::PointF& point) {}
void OhmBrowserWindow::PreHandleDragExit() {}
void OhmBrowserWindow::HandleDragEnded() {}

// A command's keys reach the page first or not as its preference says, as
// the Mac's key monitor decides; the interface hands the shell the core's
// bindings for its window.
content::KeyboardEventProcessingResult OhmBrowserWindow::PreHandleKeyboardEvent(
    const input::NativeWebKeyboardEvent& event) {
  return ohm::DesktopHost::Get().OfferKey(browser_, event, ohm::KeyStage::kBeforePage)
             ? content::KeyboardEventProcessingResult::HANDLED
             : content::KeyboardEventProcessingResult::NOT_HANDLED;
}

// The page let the key go, so the command it is bound to runs, as the Mac's
// menu bar runs it then.
bool OhmBrowserWindow::HandleKeyboardEvent(const input::NativeWebKeyboardEvent& event) {
  if (ohm::DesktopHost::Get().OfferKey(browser_, event, ohm::KeyStage::kLetGo)) return true;
  // F7 belongs to the engine when the document has focus. Ohm's interface
  // has its own keyboard delegate and does not offer the notice.
  if (event.GetType() != input::NativeWebKeyboardEvent::Type::kRawKeyDown ||
      event.windows_key_code != ui::VKEY_F7 ||
      (event.GetModifiers() & (blink::WebInputEvent::kKeyModifiers | blink::WebInputEvent::kIsAutoRepeat)) != 0) {
    return false;
  }
  ShowCaretBrowsingDialog();
  return true;
}

std::unique_ptr<FindBar> OhmBrowserWindow::CreateFindBar() {
  return std::make_unique<OhmFindBar>();
}

web_modal::WebContentsModalDialogHost* OhmBrowserWindow::GetWebContentsModalDialogHost() {
  return &modal_dialog_host_;
}

web_modal::WebContentsModalDialogHost* OhmBrowserWindow::GetWebContentsModalDialogHostFor(
    content::WebContents* web_contents) {
  return &modal_dialog_host_;
}

void OhmBrowserWindow::ShowAvatarBubbleFromAvatarButton(bool is_source_accelerator) {
  Unavailable(UnavailableFeature::kProfiles);
}

void OhmBrowserWindow::ShowHatsDialog(const std::string& site_id,
                                        const std::optional<std::string>& hats_histogram_name,
                                        const std::optional<uint64_t> hats_survey_ukm_id,
                                        base::OnceClosure success_callback,
                                        base::OnceClosure failure_callback,
                                        const SurveyBitsData& product_specific_bits_data,
                                        const SurveyStringData& product_specific_string_data) {}

ExclusiveAccessContext* OhmBrowserWindow::GetExclusiveAccessContext() {
  return &exclusive_access_context_;
}

std::string OhmBrowserWindow::GetWorkspace() const {
  return {};
}

bool OhmBrowserWindow::IsVisibleOnAllWorkspaces() const {
  return false;
}

void OhmBrowserWindow::ShowEmojiPanel() {
  ui::ShowEmojiPanel();
}

std::unique_ptr<content::EyeDropper> OhmBrowserWindow::OpenEyeDropper(content::RenderFrameHost* frame,
                                                                        content::EyeDropperListener* listener) {
  Unavailable(UnavailableFeature::kEyeDropper);
  return {};
}

void OhmBrowserWindow::ShowCaretBrowsingDialog() {
  Unavailable(UnavailableFeature::kCaretBrowsing);
}

void OhmBrowserWindow::CreateTabSearchBubble() {}
void OhmBrowserWindow::CloseTabSearchBubble() {}

void OhmBrowserWindow::ShowIncognitoClearBrowsingDataDialog() {
  Unavailable(UnavailableFeature::kPrivateBrowsing);
}

void OhmBrowserWindow::ShowIncognitoHistoryDisclaimerDialog() {
  Unavailable(UnavailableFeature::kPrivateBrowsing);
}

bool OhmBrowserWindow::IsUnframedModeEnabled() const {
  return false;
}

bool OhmBrowserWindow::GetCanResize() {
  views::Widget* widget = WidgetFor(browser_);
  return widget && widget->widget_delegate() && widget->widget_delegate()->CanResize();
}

ui::mojom::WindowShowState OhmBrowserWindow::GetWindowShowState() const {
  if (IsFullscreen()) return ui::mojom::WindowShowState::kFullscreen;
  if (IsMinimized()) return ui::mojom::WindowShowState::kMinimized;
  if (IsMaximized()) return ui::mojom::WindowShowState::kMaximized;
  return ui::mojom::WindowShowState::kNormal;
}

void OhmBrowserWindow::ShowChromeLabs() {
  Unavailable(UnavailableFeature::kChromeLabs);
}

BrowserView* OhmBrowserWindow::AsBrowserView() {
  return nullptr;
}

void OhmBrowserWindow::DeleteBrowserWindow() {
  delete this;
}
