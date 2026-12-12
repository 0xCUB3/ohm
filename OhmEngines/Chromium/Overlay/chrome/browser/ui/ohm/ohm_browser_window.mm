// Adapted from Mori (MIT), commit b5b29c2e29061f9b2009e8cc0b2756c6ad62bb20.
// Copyright (c) 2026 Mori contributors. See OhmEngines/Chromium/ThirdParty/Mori-LICENSE.
// Ohm BrowserWindow: mostly inert (SwiftUI owns the chrome); window-level
// queries answer against the assigned native Ohm NSWindow.

#include "chrome/browser/ui/ohm/ohm_browser_window.h"
#include <type_traits>
static_assert(!std::is_abstract_v<OhmBrowserWindow>);

#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import "OhmChromiumHost.h"

#include "base/functional/bind.h"
#include "base/location.h"
#include "base/strings/sys_string_conversions.h"
#include "chrome/browser/share/share_attempt.h"
#include "chrome/browser/ui/browser.h"
#include "chrome/browser/ui/autofill/autofill_bubble_handler.h"
#include "chrome/browser/ui/autofill/save_address_bubble_controller.h"
#include "chrome/browser/ui/autofill/update_address_bubble_controller.h"
#include "chrome/browser/ui/ohm/ohm_chrome_hooks.h"
#include "chrome/browser/ui/tabs/tab_strip_model.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/ui/exclusive_access/exclusive_access_bubble.h"
#include "chrome/browser/ui/exclusive_access/exclusive_access_bubble_type.h"
#include "chrome/browser/ui/exclusive_access/exclusive_access_manager.h"
#include "chrome/browser/ui/exclusive_access/fullscreen_controller.h"
#include "chrome/browser/ui/browser_window/public/browser_window_features.h"
#include "chrome/browser/ui/unload_controller.h"
#include "chrome/browser/ui/views/bubble_anchor_util_views.h"
#include "components/input/native_web_keyboard_event.h"
#include "components/web_modal/modal_dialog_host.h"
#include "content/public/browser/keyboard_event_processing_result.h"
#include "ui/base/mojom/window_show_state.mojom.h"
#include "ui/gfx/range/range.h"
#include "ui/gfx/mac/coordinate_conversion.h"
#include "chrome/browser/themes/theme_service.h"
#include "ui/native_theme/native_theme.h"
#include "ui/color/color_provider_manager.h"


namespace {

// How long after a page leaves the fullscreen window it showed alone in the
// window keeps its fullscreen against a held Escape: longer than Chromium waits
// for a held Escape before it ends the browser's fullscreen.
constexpr base::TimeDelta kPageEscapeHoldGuard = base::Milliseconds(2000);

// Ohm's chrome shortcuts (⌘S toggle sidebar, ⌘T toggle omnibox, …) belong to
// the SwiftUI registry. Claim them here — in the browser's keyboard pre-handler
// — so they win *before* the focused web page or Chromium's own commands
// (Save Page As on ⌘S, New Tab on ⌘T) can act. This is what makes the
// shortcuts fire reliably while web content has focus, instead of racing the
// app-level NSEvent monitor and Chromium's native accelerators (the
// intermittent "needs two presses" behavior).
bool HandleOhmShortcut(const input::NativeWebKeyboardEvent& event) {
  // Only fire on the raw key-down; ignore synthesized char and key-up events.
  if (event.GetType() != input::NativeWebKeyboardEvent::Type::kRawKeyDown) {
    return false;
  }
  NSEvent* ns_event = event.os_event.Get();
  if (!ns_event || ns_event.type != NSEventTypeKeyDown) {
    return false;
  }
  return [ohm::MacUI() handleShortcutEvent:ns_event] == YES;
}

NSString* OriginDisclosureLabel(const url::Origin& origin) {
  const std::string serialized_origin = origin.Serialize();
  if (serialized_origin.empty() || serialized_origin == "null") {
    return @"Ohm Browser";
  }
  return base::SysUTF8ToNSString(serialized_origin);
}

void ConfigureDisclosureLabel(NSTextField* label,
                              NSFont* font,
                              NSColor* color) {
  label.font = font;
  label.textColor = color;
  label.backgroundColor = NSColor.clearColor;
  label.bordered = NO;
  label.editable = NO;
  label.selectable = NO;
  label.lineBreakMode = NSLineBreakByTruncatingMiddle;
}

class OhmAutofillBubbleHandler final : public autofill::AutofillBubbleHandler {
 public:
  OhmAutofillBubbleHandler() = default;
  ~OhmAutofillBubbleHandler() override = default;

  autofill::AutofillBubbleBase* ShowSaveCreditCardBubble(
      content::WebContents* web_contents,
      autofill::SaveCardBubbleController* controller,
      bool is_user_gesture) override {
    Unavailable(OhmUnavailableFeaturePaymentAutofill);
    return nullptr;
  }

  autofill::AutofillBubbleBase* ShowIbanBubble(
      content::WebContents* web_contents,
      autofill::IbanBubbleController* controller,
      bool is_user_gesture,
      autofill::IbanBubbleType bubble_type) override {
    Unavailable(OhmUnavailableFeaturePaymentAutofill);
    return nullptr;
  }

  autofill::AutofillBubbleBase* ShowOfferNotificationBubble(
      content::WebContents* web_contents,
      autofill::OfferNotificationBubbleController* controller,
      bool is_user_gesture) override {
    Unavailable(OhmUnavailableFeatureAutofillOffers);
    return nullptr;
  }

  autofill::AutofillBubbleBase* ShowSaveAutofillAiDataBubble(
      content::WebContents* web_contents,
      autofill::AutofillAiImportDataController* controller) override {
    Unavailable(OhmUnavailableFeatureAutofillAI);
    return nullptr;
  }

  autofill::AutofillBubbleBase* ShowAutofillAiLocalSaveNotification(
      content::WebContents* web_contents,
      autofill::AutofillAiImportDataController* controller) override {
    Unavailable(OhmUnavailableFeatureAutofillAI);
    return nullptr;
  }

  autofill::AutofillBubbleBase* ShowSaveAddressProfileBubble(
      content::WebContents* web_contents,
      std::unique_ptr<autofill::SaveAddressBubbleController> controller,
      bool is_user_gesture) override {
    Unavailable(OhmUnavailableFeatureAddressAutofill);
    return nullptr;
  }

#if BUILDFLAG(ENABLE_DICE_SUPPORT)
  autofill::AutofillBubbleBase* ShowAddressSignInPromo(
      content::WebContents* web_contents,
      const autofill::AutofillProfile& autofill_profile) override {
    Unavailable(OhmUnavailableFeatureAddressAutofillSignIn);
    return nullptr;
  }
#endif

  autofill::AutofillBubbleBase* ShowUpdateAddressProfileBubble(
      content::WebContents* web_contents,
      std::unique_ptr<autofill::UpdateAddressBubbleController> controller,
      bool is_user_gesture) override {
    Unavailable(OhmUnavailableFeatureAddressAutofill);
    return nullptr;
  }

  autofill::AutofillBubbleBase* ShowFilledCardInformationBubble(
      content::WebContents* web_contents,
      autofill::FilledCardInformationBubbleController* controller,
      bool is_user_gesture) override {
    Unavailable(OhmUnavailableFeaturePaymentAutofill);
    return nullptr;
  }

  autofill::AutofillBubbleBase* ShowVirtualCardEnrollBubble(
      content::WebContents* web_contents,
      autofill::VirtualCardEnrollBubbleController* controller,
      bool is_user_gesture) override {
    Unavailable(OhmUnavailableFeatureVirtualCardEnrollment);
    return nullptr;
  }

  autofill::AutofillBubbleBase* ShowVirtualCardEnrollConfirmationBubble(
      content::WebContents* web_contents,
      autofill::VirtualCardEnrollBubbleController* controller) override {
    Unavailable(OhmUnavailableFeatureVirtualCardEnrollment);
    return nullptr;
  }

  autofill::AutofillBubbleBase* ShowMandatoryReauthBubble(
      content::WebContents* web_contents,
      autofill::MandatoryReauthBubbleController* controller,
      bool is_user_gesture,
      autofill::MandatoryReauthBubbleType bubble_type) override {
    Unavailable(OhmUnavailableFeatureAutofillReauthentication);
    return nullptr;
  }

  autofill::AutofillBubbleBase* ShowSaveCardConfirmationBubble(
      content::WebContents* web_contents,
      autofill::SaveCardBubbleController* controller) override {
    Unavailable(OhmUnavailableFeaturePaymentAutofill);
    return nullptr;
  }

  autofill::AutofillBubbleBase* ShowSaveIbanConfirmationBubble(
      content::WebContents* web_contents,
      autofill::IbanBubbleController* controller) override {
    Unavailable(OhmUnavailableFeaturePaymentAutofill);
    return nullptr;
  }

  autofill::AutofillBubbleBase* ShowOmniboxAutofillBubble(
      content::WebContents*, autofill::OmniboxAutofillBubbleController*) override {
    Unavailable(OhmUnavailableFeatureAutofill);
    return nullptr;
  }
  autofill::AutofillBubbleBase* ShowPaymentsChurnedUsersBubble(
      content::WebContents*, autofill::PaymentsChurnedUsersBubbleController*, bool) override {
    Unavailable(OhmUnavailableFeaturePaymentAutofill);
    return nullptr;
  }

  autofill::AutofillBubbleBase* ShowPaymentsChurnedUsersConfirmationBubble(
      content::WebContents*, autofill::PaymentsChurnedUsersBubbleController*) override {
    Unavailable(OhmUnavailableFeaturePaymentAutofill);
    return nullptr;
  }

  autofill::AutofillBubbleBase* ShowWalletReminderNoticeBubble(
      content::WebContents*, autofill::WalletReminderNoticeBubbleController*, bool) override {
    Unavailable(OhmUnavailableFeaturePaymentAutofill);
    return nullptr;
  }
 private:
  static void Unavailable(OhmUnavailableFeature feature) {
    [ohm::MacUI() showUnavailableFeature:feature];
  }
};

}  // namespace

OhmBrowserWindow::OhmBrowserWindow(Browser* browser)
    : browser_(browser),
      modal_dialog_host_(browser),
      exclusive_access_context_(browser),
      location_bar_(browser) {
  ohm::OnBrowserWindowCreated(browser);
}

// --- OhmFindBar --------------------------------------------------------------

FindBarController* OhmFindBar::GetFindBarController() const {
  return controller_;
}

void OhmFindBar::SetFindBarController(FindBarController* find_bar_controller) { controller_ = find_bar_controller; }

void OhmFindBar::Show(bool animate, bool focus) {}

void OhmFindBar::Hide(bool animate) {}

void OhmFindBar::SetFocusAndSelection() {}

void OhmFindBar::ClearResults( const find_in_page::FindNotificationDetails& results) {}

void OhmFindBar::StopAnimation() {}

void OhmFindBar::MoveWindowIfNecessary() {}

void OhmFindBar::SetFindTextAndSelectedRange( const std::u16string& find_text, const gfx::Range& selected_range) {}

std::u16string_view OhmFindBar::GetFindText() const {
  return {};
}

gfx::Range OhmFindBar::GetSelectedRange() const {
  return {};
}

void OhmFindBar::UpdateUIForFindResult( const find_in_page::FindNotificationDetails& result, const std::u16string& find_text) {}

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

// --- OhmLocationBar ---------------------------------------------------------

void OhmLocationBar::FocusLocation(bool is_user_initiated, bool clear_focus_if_failed) {}

void OhmLocationBar::FocusSearch() {}

// Chromium announces omnibox changes through its own location bar, which Ohm
// never shows; Ohm's address field speaks for itself.
void OhmLocationBar::AnnounceAlert(const std::u16string& announcement) {}

void OhmLocationBar::UpdateFocusBehavior(bool toolbar_visible) {}

void OhmLocationBar::UpdateContentSettingsIcons() {
  // Chromium reports a page's site state here — a blocked pop-up among it.
  // Ohm draws that state in its own Site Controls.
  ohm::UpdateSiteIndicators(browser_->tab_strip_model()->GetActiveWebContents());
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

// --- OhmExclusiveAccessContext ---------------------------------------------

OhmExclusiveAccessContext::OhmExclusiveAccessContext(Browser* browser)
    : browser_(browser) {
  // A Ohm window holds a Browser for each profile it shows, and each hears
  // the window it answers for.
  NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
  NSMutableArray* observers = [NSMutableArray array];
  for (NSNotificationName name in @[ NSWindowDidEnterFullScreenNotification,
                                      NSWindowDidExitFullScreenNotification ]) {
    const bool entered = [name isEqualToString:NSWindowDidEnterFullScreenNotification];
    [observers addObject:[center addObserverForName:name
                                              object:nil
                                               queue:nil
                                          usingBlock:^(NSNotification* notification) {
                                            if (notification.object == ohm::WindowForBrowser(browser_)) {
                                              WindowFullscreenChanged(entered);
                                            }
                                          }]];
  }
  window_fullscreen_observers_ = (__bridge_retained void*)observers;
}

OhmExclusiveAccessContext::~OhmExclusiveAccessContext() {
  NSArray* observers = (__bridge_transfer NSArray*)window_fullscreen_observers_;
  window_fullscreen_observers_ = nullptr;
  for (id observer in observers) {
    [NSNotificationCenter.defaultCenter removeObserver:observer];
  }
  HideFullscreenDisclosure(ExclusiveAccessBubbleHideReason::kInterrupted);
}

Profile* OhmExclusiveAccessContext::GetProfile() {
  return browser_->GetProfile();
}

bool OhmExclusiveAccessContext::IsFullscreen() const {
  NSWindow* window = ohm::WindowForBrowser(browser_);
  return window && (window.styleMask & NSWindowStyleMaskFullScreen);
}

void OhmExclusiveAccessContext::EnterFullscreen(
    const url::Origin& origin,
    ExclusiveAccessBubbleType bubble_type,
    FullscreenTabParams fullscreen_tab_params) {
  // Only a page's own request shows the page alone. The browser's or an
  // extension's fullscreen keeps Ohm's chrome around the page.
  content::WebContents* contents = GetWebContentsForExclusiveAccess();
  if (contents && !exclusive_access_bubble::IsExclusiveAccessModeBrowserFullscreen(bubble_type)) {
    content_fullscreen_ = contents->GetWeakPtr();
    ohm::ReportContentFullscreen(contents, true);
  }
  NSWindow* window = ohm::WindowForBrowser(browser_);
  if (window && !(window.styleMask & NSWindowStyleMaskFullScreen)) {
    // The disclosure shows once the window is fullscreen, where it belongs.
    [window toggleFullScreen:nil];
    return;
  }
  UpdateExclusiveAccessBubble({.origin = origin, .type = bubble_type}, {});
}

void OhmExclusiveAccessContext::ExitFullscreen() {
  EndContentFullscreen();
  HideFullscreenDisclosure(ExclusiveAccessBubbleHideReason::kInterrupted);
  NSWindow* window = ohm::WindowForBrowser(browser_);
  if (window && (window.styleMask & NSWindowStyleMaskFullScreen)) {
    [window toggleFullScreen:nil];
  }
}

void OhmExclusiveAccessContext::WindowFullscreenChanged(bool entered) {
  // Chromium's own windows report every transition, as the fullscreen
  // controller expects: entering shows its disclosure, and leaving ends the
  // page's fullscreen however the window left.
  ExclusiveAccessManager::From(browser_)
      ->fullscreen_controller()
      ->WindowFullscreenStateChanged();
  if (!entered) {
    EndContentFullscreen();
  }
}

void OhmExclusiveAccessContext::UpdateUIForTabFullscreen() {
  // A page's fullscreen in a window that is already fullscreen neither enters
  // nor leaves the window's fullscreen: Chromium only updates the window's UI,
  // as its own windows hide their toolbar. The page shows alone while it holds
  // the window's exclusive access, and goes back among Ohm's chrome when it
  // lets go, leaving the window fullscreen as it was.
  content::WebContents* contents = GetWebContentsForExclusiveAccess();
  FullscreenController* controller =
      ExclusiveAccessManager::From(browser_)->fullscreen_controller();
  if (contents && controller->exclusive_access_tab() == contents) {
    content_fullscreen_ = contents->GetWeakPtr();
    ohm::ReportContentFullscreen(contents, true);
    return;
  }
  if (content_fullscreen_) {
    page_left_fullscreen_window_ = base::TimeTicks::Now();
  }
  EndContentFullscreen();
}

void OhmExclusiveAccessContext::EndContentFullscreen() {
  content::WebContents* contents = content_fullscreen_.get();
  content_fullscreen_.reset();
  if (contents) {
    ohm::ReportContentFullscreen(contents, false);
  }
}

void OhmExclusiveAccessContext::UpdateExclusiveAccessBubble(
    const ExclusiveAccessBubbleParams& params,
    ExclusiveAccessBubbleHideCallback first_hide_callback) {
  // Ohm discloses a page's fullscreen. The browser's or an extension's keeps
  // Ohm's chrome and needs no instruction.
  const bool should_close_bubble =
      (!params.has_download &&
       params.type == EXCLUSIVE_ACCESS_BUBBLE_TYPE_NONE) ||
      exclusive_access_bubble::IsExclusiveAccessModeBrowserFullscreen(params.type);
  if (should_close_bubble) {
    if (first_hide_callback) {
      std::move(first_hide_callback)
          .Run(ExclusiveAccessBubbleHideReason::kNotShown);
    }
    HideFullscreenDisclosure(ExclusiveAccessBubbleHideReason::kInterrupted);
    return;
  }
  ShowFullscreenDisclosure(params.origin, std::move(first_hide_callback));
}

bool OhmExclusiveAccessContext::IsExclusiveAccessBubbleDisplayed() const {
  return exclusive_access_bubble_visible_;
}

void OhmExclusiveAccessContext::OnExclusiveAccessUserInput() {
  NSPanel* panel = (__bridge NSPanel*)fullscreen_disclosure_;
  if (panel) {
    [panel orderFront:nil];
  }
}

content::WebContents* OhmExclusiveAccessContext::GetWebContentsForExclusiveAccess() {
  return browser_->tab_strip_model()->GetActiveWebContents();
}

bool OhmExclusiveAccessContext::CanUserEnterFullscreen() const {
  return true;
}

bool OhmExclusiveAccessContext::CanUserExitFullscreen() const {
  // The Escape that ends a page's fullscreen ends only the page's. Chromium
  // ends the browser's fullscreen when Escape is held, and a page going back
  // among Ohm's chrome leaves the window for a moment, so the key's release
  // can reach the window instead of the page, and a tap would read as held.
  return base::TimeTicks::Now() - page_left_fullscreen_window_ > kPageEscapeHoldGuard;
}

void OhmExclusiveAccessContext::ShowFullscreenDisclosure(
    const url::Origin& origin,
    ExclusiveAccessBubbleHideCallback first_hide_callback) {
  NSWindow* parent = ohm::WindowForBrowser(browser_);
  if (!parent) {
    if (first_hide_callback) {
      std::move(first_hide_callback)
          .Run(ExclusiveAccessBubbleHideReason::kNotShown);
    }
    return;
  }

  HideFullscreenDisclosure(ExclusiveAccessBubbleHideReason::kInterrupted);

  const NSRect parent_frame = parent.frame;
  const CGFloat width = std::min<CGFloat>(
      520.0, std::max<CGFloat>(320.0, parent_frame.size.width - 48.0));
  const CGFloat height = 72.0;
  const NSRect frame = NSMakeRect(NSMidX(parent_frame) - width / 2.0,
                                  NSMaxY(parent_frame) - height - 28.0,
                                  width, height);

  NSPanel* panel =
      [[NSPanel alloc] initWithContentRect:frame
                                 styleMask:NSWindowStyleMaskBorderless |
                                           NSWindowStyleMaskNonactivatingPanel
                                   backing:NSBackingStoreBuffered
                                     defer:NO];
  panel.opaque = NO;
  panel.backgroundColor = NSColor.clearColor;
  panel.hasShadow = YES;
  panel.ignoresMouseEvents = YES;
  panel.level = parent.level + 1;
  panel.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary |
                             NSWindowCollectionBehaviorCanJoinAllSpaces |
                             NSWindowCollectionBehaviorTransient;

  NSView* container =
      [[NSView alloc] initWithFrame:NSMakeRect(0.0, 0.0, width, height)];
  container.wantsLayer = YES;
  container.layer.cornerRadius = 14.0;
  container.layer.masksToBounds = YES;
  container.layer.backgroundColor =
      [[NSColor colorWithCalibratedWhite:0.06 alpha:0.86] CGColor];

  NSTextField* title = [NSTextField labelWithString:@"Full screen"];
  title.frame = NSMakeRect(20.0, 45.0, width - 40.0, 18.0);
  ConfigureDisclosureLabel(
      title, [NSFont systemFontOfSize:13.0 weight:NSFontWeightSemibold],
      NSColor.whiteColor);

  NSTextField* origin_label =
      [NSTextField labelWithString:OriginDisclosureLabel(origin)];
  origin_label.frame = NSMakeRect(20.0, 26.0, width - 40.0, 16.0);
  ConfigureDisclosureLabel(origin_label,
                           [NSFont systemFontOfSize:12.0
                                             weight:NSFontWeightRegular],
                           [NSColor colorWithCalibratedWhite:1.0 alpha:0.78]);

  NSTextField* instruction =
      [NSTextField labelWithString:@"Press Esc to exit full screen"];
  instruction.frame = NSMakeRect(20.0, 10.0, width - 40.0, 15.0);
  ConfigureDisclosureLabel(instruction,
                           [NSFont systemFontOfSize:11.0
                                             weight:NSFontWeightRegular],
                           [NSColor colorWithCalibratedWhite:1.0 alpha:0.58]);

  [container addSubview:title];
  [container addSubview:origin_label];
  [container addSubview:instruction];
  panel.contentView = container;

  [parent addChildWindow:panel ordered:NSWindowAbove];
  [panel orderFront:nil];

  fullscreen_disclosure_ = (__bridge_retained void*)panel;
  fullscreen_disclosure_hide_callback_ = std::move(first_hide_callback);
  exclusive_access_bubble_visible_ = true;
  fullscreen_disclosure_timer_.Start(
      FROM_HERE, ExclusiveAccessBubble::kShowTime,
      base::BindOnce(&OhmExclusiveAccessContext::HideFullscreenDisclosure,
                     base::Unretained(this),
                     ExclusiveAccessBubbleHideReason::kTimeout));
}

void OhmExclusiveAccessContext::HideFullscreenDisclosure(
    ExclusiveAccessBubbleHideReason reason) {
  fullscreen_disclosure_timer_.Stop();
  NSPanel* panel = (__bridge_transfer NSPanel*)fullscreen_disclosure_;
  fullscreen_disclosure_ = nullptr;
  exclusive_access_bubble_visible_ = false;

  if (panel) {
    [panel.parentWindow removeChildWindow:panel];
    [panel orderOut:nil];
    [panel close];
  }

  if (fullscreen_disclosure_hide_callback_) {
    std::move(fullscreen_disclosure_hide_callback_).Run(reason);
  }
}

OhmBrowserWindow::~OhmBrowserWindow() {
  // As Chromium's own windows do, the Browser's window features are torn down
  // before the window goes, in the order their dependencies need. Left to
  // ~Browser, they are destroyed in member order, and a feature can outlive
  // one it observes, as the contextual tasks close button outlives the
  // immersive mode controller.
  browser_->GetFeatures().TearDownPreBrowserWindowDestruction();
  ohm::OnBrowserWindowDestroyed(browser_);
}

// --- OhmModalDialogHost ----------------------------------------------------

OhmModalDialogHost::~OhmModalDialogHost() {
  for (auto& observer : observers_) {
    observer.OnHostDestroying();
  }
}

gfx::NativeView OhmModalDialogHost::GetHostView() const {
  return gfx::NativeView(ohm::WindowForBrowser(browser_).contentView);
}

gfx::Point OhmModalDialogHost::GetDialogPosition(const gfx::Size& size) {
  NSView* content = ohm::WindowForBrowser(browser_).contentView;
  const int width = content ? NSWidth(content.bounds) : 1280;
  return gfx::Point(std::max(0, (width - size.width()) / 2), 64);
}

gfx::Size OhmModalDialogHost::GetMaximumDialogSize() {
  NSView* content = ohm::WindowForBrowser(browser_).contentView;
  if (!content) {
    return gfx::Size(1200, 760);
  }
  return gfx::Size(NSWidth(content.bounds), NSHeight(content.bounds));
}

void OhmModalDialogHost::AddObserver(
    web_modal::ModalDialogHostObserver* observer) {
  observers_.AddObserver(observer);
}

void OhmModalDialogHost::RemoveObserver(
    web_modal::ModalDialogHostObserver* observer) {
  observers_.RemoveObserver(observer);
}

bool OhmBrowserWindow::IsMaximized() const {
  return ohm::WindowForBrowser(browser_).isZoomed;
}

bool OhmBrowserWindow::IsMinimized() const {
  return ohm::WindowForBrowser(browser_).isMiniaturized;
}

bool OhmBrowserWindow::IsFullscreen() const {
  return (ohm::WindowForBrowser(browser_).styleMask & NSWindowStyleMaskFullScreen) != 0;
}

// An extension's popup that shows as a tab leaves the person's window alone.
void OhmBrowserWindow::Hide() {
  if (ohm::OwnsWindow(browser_)) [ohm::WindowForBrowser(browser_) orderOut:nil];
}

void OhmBrowserWindow::ShowInactive() {
  ohm::OnEngineWindowShown(browser_, false);
  [ohm::WindowForBrowser(browser_) orderFront:nil];
}

void OhmBrowserWindow::Deactivate() {}

void OhmBrowserWindow::Maximize() {
  if (ohm::OwnsWindow(browser_) && !IsMaximized()) [ohm::WindowForBrowser(browser_) zoom:nil];
}

void OhmBrowserWindow::Minimize() {
  if (ohm::OwnsWindow(browser_)) [ohm::WindowForBrowser(browser_) miniaturize:nil];
}

void OhmBrowserWindow::Restore() {
  if (!ohm::OwnsWindow(browser_)) return;
  NSWindow* window = ohm::WindowForBrowser(browser_);
  if (window.isMiniaturized) [window deminiaturize:nil];
  if (window.isZoomed) [window zoom:nil];
}

void OhmBrowserWindow::FlashFrame(bool flash) {}

ui::ZOrderLevel OhmBrowserWindow::GetZOrderLevel() const {
  return ui::ZOrderLevel::kNormal;
}

void OhmBrowserWindow::SetZOrderLevel(ui::ZOrderLevel order) {}

bool OhmBrowserWindow::IsOnCurrentWorkspace() const {
  return ohm::WindowForBrowser(browser_).isOnActiveSpace;
}

bool OhmBrowserWindow::IsVisibleOnScreen() const {
  return (ohm::WindowForBrowser(browser_).occlusionState & NSWindowOcclusionStateVisible) != 0;
}

void OhmBrowserWindow::SetTopControlsShownRatio(content::WebContents* web_contents, float ratio) {}

bool OhmBrowserWindow::DoBrowserControlsShrinkRendererSize( const content::WebContents* contents) const {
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
  return {};
}

void OhmBrowserWindow::SetTopControlsGestureScrollInProgress(bool in_progress) {}

std::vector<StatusBubble*> OhmBrowserWindow::GetStatusBubbles() {
  return {};
}

void OhmBrowserWindow::UpdateTitleBar() {}

void OhmBrowserWindow::UpdateLoadingAnimations(bool is_visible) {}




void OhmBrowserWindow::OnActiveTabChanged(content::WebContents* old_contents, content::WebContents* new_contents, int index, int reason) {}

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

// Ohm's menus are its own, so no Chromium menu asks this window for its
// command shortcuts.
ui::AcceleratorProvider* OhmBrowserWindow::GetAcceleratorProvider() {
  return nullptr;
}

// Ohm's toolbar is its own, so this window pins no Chromium toolbar actions.
PinnedToolbarActions* OhmBrowserWindow::GetPinnedToolbarActions() {
  return nullptr;
}

void OhmBrowserWindow::SetFocusToLocationBar(bool is_user_initiated) {
  [ohm::MacUI() focusLocation];
}

void OhmBrowserWindow::UpdateReloadStopState(bool is_loading, bool force) {}

void OhmBrowserWindow::UpdateToolbar(content::WebContents* contents) {}

bool OhmBrowserWindow::UpdateToolbarSecurityState() {
  return false;
}

void OhmBrowserWindow::UpdateCustomTabBarVisibility(bool visible, bool animate) {}

// Chrome dims its contents view while a DevTools-owned modal dialog is up. The
// dialog is presented as a sheet on the Ohm window, which draws its own
// dimming, so there is no separate scrim to show or hide.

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

void OhmBrowserWindow::ShowIntentPickerBubble( std::vector<apps::IntentPickerAppInfo> app_info, bool show_stay_in_chrome, bool show_remember_selection, apps::IntentPickerBubbleType bubble_type, const std::optional<url::Origin>& initiating_origin, IntentPickerResponse callback) {
  if (app_info.empty()) {
    std::move(callback).Run(std::string(), apps::PickerEntryType::kUnknown,
                            apps::IntentPickerCloseReason::STAY_IN_CHROME,
                            false);
    return;
  }

  NSAlert* alert = [[NSAlert alloc] init];
  alert.messageText = @"Open this link in another app?";
  alert.informativeText = @"Choose an app or keep browsing in Ohm.";
  alert.alertStyle = NSAlertStyleInformational;
  for (const auto& app : app_info) {
    [alert addButtonWithTitle:base::SysUTF8ToNSString(app.display_name)];
  }
  [alert addButtonWithTitle:@"Stay in Ohm"];

  NSModalResponse response = [alert runModal];
  NSInteger selected = response - NSAlertFirstButtonReturn;
  if (selected >= 0 && selected < static_cast<NSInteger>(app_info.size())) {
    const auto& app = app_info[static_cast<size_t>(selected)];
    std::move(callback).Run(app.launch_name, app.type,
                            apps::IntentPickerCloseReason::OPEN_APP,
                            false);
    return;
  }
  std::move(callback).Run(std::string(), apps::PickerEntryType::kUnknown,
                          apps::IntentPickerCloseReason::STAY_IN_CHROME,
                          false);
}

// Ohm keeps a page by pinning its tab, so bookmarking is that.
void OhmBrowserWindow::ShowBookmarkBubble(const GURL& url, bool already_bookmarked) {
  [ohm::MacUI() bookmarkActivePage];
}

ShowTranslateBubbleResult OhmBrowserWindow::ShowTranslateBubble( content::WebContents* contents, translate::TranslateStep step, const std::string& source_language, const std::string& target_language, translate::TranslateErrors error_type, bool is_user_gesture) {
  if (contents) {
    [ohm::MacUI() translatePage];
  }
  return {};
}

DownloadBubbleUIController* OhmBrowserWindow::GetDownloadBubbleUIController() {
  return nullptr;
}

void OhmBrowserWindow::ConfirmBrowserCloseWithPendingDownloads( int download_count, DownloadCloseType dialog_type, base::OnceCallback<void(bool)> callback) {
  NSAlert* alert = [[NSAlert alloc] init];
  alert.messageText = download_count == 1
                          ? @"A download is still in progress."
                          : [NSString stringWithFormat:@"%d downloads are still in progress.",
                                                       download_count];
  alert.informativeText = @"Closing Ohm now will cancel unfinished downloads.";
  alert.alertStyle = NSAlertStyleWarning;
  [alert addButtonWithTitle:@"Close Anyway"];
  [alert addButtonWithTitle:@"Keep Browsing"];
  NSModalResponse response = [alert runModal];
  std::move(callback).Run(response == NSAlertFirstButtonReturn);
}

void OhmBrowserWindow::ShowAppMenu() {
  NSMenu* appMenu = [[NSApp.mainMenu itemAtIndex:0] submenu];
  if (!appMenu) {
    return;
  }
  NSWindow* window = ohm::WindowForBrowser(browser_);
  NSPoint point = window ? NSMakePoint(NSMidX(window.frame), NSMaxY(window.frame) - 40)
                         : NSMakePoint(24, 24);
  [appMenu popUpMenuPositioningItem:nil atLocation:point inView:nil];
}

void OhmBrowserWindow::PreHandleDragUpdate(const content::DropData& drop_data, const gfx::PointF& point) {}

void OhmBrowserWindow::PreHandleDragExit() {}

void OhmBrowserWindow::HandleDragEnded() {}

content::KeyboardEventProcessingResult OhmBrowserWindow::PreHandleKeyboardEvent( const input::NativeWebKeyboardEvent& event) {
  if (HandleOhmShortcut(event)) {
    return content::KeyboardEventProcessingResult::HANDLED;
  }
  return content::KeyboardEventProcessingResult::NOT_HANDLED;
}

bool OhmBrowserWindow::HandleKeyboardEvent( const input::NativeWebKeyboardEvent& event) {
  // Chromium offers shortcuts to the document first. Its Views window would
  // then dispatch unhandled equivalents to AppKit; Ohm owns that last step.
  NSEvent* native_event = event.os_event.Get();
  if (event.GetType() != input::NativeWebKeyboardEvent::Type::kRawKeyDown ||
      !native_event || native_event.type != NSEventTypeKeyDown ||
      !ohm::WindowForBrowser(browser_).isKeyWindow) return false;
  return [NSApp.mainMenu performKeyEquivalent:native_event];
}

std::unique_ptr<FindBar> OhmBrowserWindow::CreateFindBar() {
  return std::make_unique<OhmFindBar>();
}

web_modal::WebContentsModalDialogHost*
OhmBrowserWindow::GetWebContentsModalDialogHost() {
  return &modal_dialog_host_;
}

web_modal::WebContentsModalDialogHost*
OhmBrowserWindow::GetWebContentsModalDialogHostFor(
    content::WebContents* web_contents) {
  return &modal_dialog_host_;
}

void OhmBrowserWindow::ShowAvatarBubbleFromAvatarButton(bool is_source_accelerator) {
  [ohm::MacUI() showUnavailableFeature:OhmUnavailableFeatureProfiles];
}

void OhmBrowserWindow::ShowHatsDialog( const std::string& site_id, const std::optional<std::string>& hats_histogram_name, const std::optional<uint64_t> hats_survey_ukm_id, base::OnceClosure success_callback, base::OnceClosure failure_callback, const SurveyBitsData& product_specific_bits_data, const SurveyStringData& product_specific_string_data) {}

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
  [NSApp orderFrontCharacterPalette:nil];
}

std::unique_ptr<content::EyeDropper> OhmBrowserWindow::OpenEyeDropper( content::RenderFrameHost* frame, content::EyeDropperListener* listener) {
  [ohm::MacUI() showUnavailableFeature:OhmUnavailableFeatureEyeDropper];
  return {};
}

void OhmBrowserWindow::ShowCaretBrowsingDialog() {
  [ohm::MacUI() showUnavailableFeature:OhmUnavailableFeatureCaretBrowsing];
}

void OhmBrowserWindow::CreateTabSearchBubble() {
  [ohm::MacUI() showTabSearch];
}

void OhmBrowserWindow::CloseTabSearchBubble() {}

void OhmBrowserWindow::ShowIncognitoClearBrowsingDataDialog() {
  [ohm::MacUI() showUnavailableFeature:OhmUnavailableFeaturePrivateBrowsing];
}

void OhmBrowserWindow::ShowIncognitoHistoryDisclaimerDialog() {
  [ohm::MacUI() showUnavailableFeature:OhmUnavailableFeaturePrivateBrowsing];
}

bool OhmBrowserWindow::IsUnframedModeEnabled() const {
  return false;
}

bool OhmBrowserWindow::GetCanResize() {
  return (ohm::WindowForBrowser(browser_).styleMask & NSWindowStyleMaskResizable) != 0;
}

ui::mojom::WindowShowState OhmBrowserWindow::GetWindowShowState() const {
  if (IsFullscreen()) return ui::mojom::WindowShowState::kFullscreen;
  if (IsMinimized()) return ui::mojom::WindowShowState::kMinimized;
  if (IsMaximized()) return ui::mojom::WindowShowState::kMaximized;
  return ui::mojom::WindowShowState::kNormal;
}

void OhmBrowserWindow::ShowChromeLabs() {
  [ohm::MacUI() showUnavailableFeature:OhmUnavailableFeatureChromeLabs];
}

BrowserView* OhmBrowserWindow::AsBrowserView() {
  return nullptr;
}

void OhmBrowserWindow::DeleteBrowserWindow() {
  delete this;
}

// --- Real implementations against the assigned native Ohm window -------------------

void OhmBrowserWindow::Show() {
  ohm::EnsureOhmUIStarted(browser_);
  ohm::OnEngineWindowShown(browser_, true);
}

void OhmBrowserWindow::Close() {
  // The BrowserView/WebUIBrowserWindow close protocol, minus the OS window:
  // beforeunload gets a veto, then tabs close, and TabStripEmpty() re-enters
  // Close() for the empty Browser, which schedules its own deletion. It is
  // never deleted here: the unload and tab strip code that emptied it is
  // still on the stack, as it is when a page's unload finishes the close
  // `chrome.windows.remove` started.
  UnloadController::From(browser_)->OnWindowClosing();
}

bool OhmBrowserWindow::IsActive() const {
  return ohm::WindowForBrowser(browser_).isKeyWindow;
}

void OhmBrowserWindow::Activate() {
  // Chromium brings a page forward by making it the Browser's active tab and
  // then asking for its window, as a Picture in Picture window's return
  // control does. Ohm shows that page's own window, Space and tab instead.
  if (ohm::ReturnFromPictureInPicture(browser_->tab_strip_model()->GetActiveWebContents())) {
    return;
  }
  [ohm::WindowForBrowser(browser_) makeKeyAndOrderFront:nil];
}

gfx::NativeWindow OhmBrowserWindow::GetNativeWindow() const {
  return gfx::NativeWindow(ohm::WindowForBrowser(browser_));
}

gfx::Rect OhmBrowserWindow::GetBounds() const {
  NSWindow* window = ohm::WindowForBrowser(browser_);
  if (!window) {
    return gfx::Rect(0, 0, 1280, 820);
  }
  return gfx::ScreenRectFromNSRect(window.frame);
}

gfx::Rect OhmBrowserWindow::GetRestoredBounds() const {
  NSWindow* window = ohm::WindowForBrowser(browser_);
  if (!window) return GetBounds();
  return gfx::ScreenRectFromNSRect([ohm::MacUI() restoredFrameForWindow:window]);
}

ui::mojom::WindowShowState OhmBrowserWindow::GetRestoredState() const {
  NSWindow* window = ohm::WindowForBrowser(browser_);
  const bool zoomed = IsFullscreen() ? [ohm::MacUI() wasWindowZoomedBeforeFullScreen:window] : IsMaximized();
  return zoomed ? ui::mojom::WindowShowState::kMaximized : ui::mojom::WindowShowState::kNormal;
}

bool OhmBrowserWindow::IsVisible() const {
  return ohm::WindowForBrowser(browser_).isVisible;
}

void OhmBrowserWindow::SetBounds(const gfx::Rect& bounds) {
  NSWindow* window = ohm::WindowForBrowser(browser_);
  if (!window || IsFullscreen() || !ohm::OwnsWindow(browser_)) return;
  // Chromium and extensions use the primary display's top-left origin, even
  // for windows on other displays. Use the inverse of GetBounds's conversion.
  [window setFrame:gfx::ScreenRectToNSRect(bounds) display:YES];
}

bool OhmLocationBar::IsMouseHovered() const { return false; }
bool OhmLocationBar::IsFocusWithin() const {
  NSResponder* responder = ohm::WindowForBrowser(browser_).firstResponder;
  return [responder isKindOfClass:NSTextView.class] && ((NSTextView*)responder).isFieldEditor;
}
