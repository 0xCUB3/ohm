#ifndef CHROME_BROWSER_UI_OHM_OHM_DESKTOP_HOST_H_
#define CHROME_BROWSER_UI_OHM_OHM_DESKTOP_HOST_H_

#include <atomic>
#include <map>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <vector>

#include "base/files/file_path.h"
#include "base/functional/callback_forward.h"
#include "base/functional/callback_helpers.h"
#include "base/memory/raw_ptr.h"
#include "base/callback_list.h"
#include "base/no_destructor.h"
#include "base/strings/string_util.h"
#include "base/time/time.h"
#include "base/timer/timer.h"
#include "base/values.h"
#include "chrome/browser/ui/ohm/ohm_core_library.h"
#include "chrome/browser/ui/ohm/ohm_engine_binding.h"
#include "content/public/browser/weak_document_ptr.h"
#include "ui/gfx/geometry/rect.h"
#include "ui/gfx/native_ui_types.h"
#include "url/gurl.h"
#include "url/origin.h"

class Browser;
class Profile;

namespace blink {
class WebInputEvent;
}

namespace content {
class WebContents;
}

namespace input {
struct NativeWebKeyboardEvent;
}

namespace views {
class Widget;
}

namespace input {
enum class InputEventSource;
}

#include "chrome/browser/ui/ohm/ohm_password_panel.h"

namespace ohm {

class DesktopBridge;
class DesktopHttpAuthentication;
class DesktopLoginPage;
class DesktopFrame;

// Whether this is Ohm as Setup installs it: chrome.exe in Chromium's
// layout for Ohm's install mode, <...>\Ohm\Application\chrome.exe, with
// the core and the interface beside it. The installed product is Ohm with
// no switches at all, keeps its profiles in Chromium's own folder for the
// install mode, and updates itself; a development engine is Ohm only when
// launched with --ohm-control-plane and a profile folder of its own.
bool IsInstalledProduct();

// What Chromium offers that Ohm's desktop interface answers with a notice
// instead, as the Mac's OhmUnavailableFeature does.
enum class UnavailableFeature {
  kAutofill,
  kPaymentAutofill,
  kAddressAutofill,
  kAutofillAI,
  kProfiles,
  kEyeDropper,
  kCaretBrowsing,
  kPrivateBrowsing,
  kChromeLabs,
  kTranslation,
};

// What a Ohm window shows, as the Mac's BrowserMacWindowKind: a browser
// window over the person's own Spaces, which the core saves for the next
// launch; the one private browsing window; or a Quick Window, which shows one
// page of a Space. The core's window stack holds only browser windows.
enum class WindowKind {
  kBrowser,
  kPrivate,
  kQuick,
  kBlank,
};

// The kind's name, which the interface's address and `hello` carry.
const char* WindowKindName(WindowKind kind);

// Why a window is asked to close: the person closed it (its button, Alt+F4,
// the taskbar), Ohm quits with the core's approval, or Ohm quits for an
// update the core approved. Only a window closed by the person still asks.
enum class CloseReason {
  kWindow,
  kQuit,
  kUpdate,
};

// The reason's name, which ohmCloseRequested carries.
const char* CloseReasonName(CloseReason reason);

// The only operations available to the window's Reader control.
enum class ReaderModeAction { kProbe, kShow, kHide };

// A key a window's interface binds to one of its commands, `command`: the
// key's virtual-key code, as Chromium's own accelerators match keys, with
// exactly these modifiers held, and who answers it while a focused page or
// field uses it too, as the core's shortcut preference says.
struct Shortcut {
  std::string command;
  int key_code = 0;
  bool control = false;
  bool shift = false;
  bool alt = false;
  // The command runs before a focused page sees the key.
  bool before_page = false;
  // A quick second press of keys a page kept runs the command.
  bool second_press = false;
  // The keys edit text, so a focused page or field sees them first and the
  // command runs only when it lets them go.
  bool yields_to_text = false;
};

// Where a key down is when the shell is offered it: about to reach the
// interface's own views, about to reach a page, or let go by either.
enum class KeyStage {
  kBeforeInterface,
  kBeforePage,
  kLetGo,
};

// Ohm's shell on the platforms whose interface Chromium draws (Windows,
// and Linux next). It owns the core app, opens the Ohm windows, each a
// widget whose whole client area is Ohm's interface, and answers the
// binding's Shell: the engine's pages are embedded into the interface, which
// places, clips and animates them, so the shell hosts no views of its own
// beside a page. Everything runs on Chromium's UI thread.
class DesktopHost : public EngineBinding::Shell {
  friend class DesktopHttpAuthentication;

 public:
  static DesktopHost& Get();

  DesktopHost(const DesktopHost&) = delete;
  DesktopHost& operator=(const DesktopHost&) = delete;

  bool started() const { return started_; }
  // Loads the core, hands the binding this shell and opens the first window.
  // `bootstrap` is the Browser startup made, in the engine's startup profile,
  // which no Space owns and the interface's own pages run in.
  void Start(Browser* bootstrap);

  // A browser window showing the interface: the saved window `window` names,
  // or a new one. It comes in front of the others when `activates`. A
  // launch's first window `launches` until the core names the saved window
  // it is.
  DesktopFrame* OpenWindow(std::optional<std::string> window = std::nullopt,
                           bool activates = true,
                           bool launches = false);
  // Brings the one private window forward, or opens it, and has it open `url`
  // in a new tab when one is given, as the Mac's openPrivateWindow and
  // openInPrivateWindow do.
  DesktopFrame* OpenBlankWindow(std::string space, std::string profile);
  std::optional<DesktopFrame*> LocateTabDrop(DesktopFrame& source, gfx::Point point) const;
  DesktopFrame* OpenTabDropWindow(DesktopFrame& source, std::string space, std::string profile,
                                  gfx::Point point, gfx::Point anchor);
  DesktopFrame* OpenPrivateWindow(std::optional<std::string> url);
  // Opens a Quick Window for `request`, the interface's own description of
  // what it shows, which the window's interface reads back from `hello`. It
  // opens over `requester`, the window that asked; or, for a link another app
  // handed Ohm (`from_app`), over that app's window that was in front when
  // the link arrived, which gets the focus back when the Quick Window closes
  // while the person is still in it.
  DesktopFrame* OpenQuickWindow(std::string request, DesktopFrame* requester, bool from_app);
  // The window `window` names, or nullptr.
  DesktopFrame* FrameFor(const std::string& window) const;
  // The window whose interface `contents` are, or nullptr.
  DesktopFrame* FrameForContents(const content::WebContents* contents) const;
  // The frame that is actually embedding a live engine page.
  DesktopFrame* FrameShowing(content::WebContents* contents) const;
  void ShowLinkPull(DesktopFrame* frame, base::DictValue report);
  DesktopFrame* FrameForPageFullscreen(const Browser* browser) const;
  // The window in use, of any kind: the one most recently active, else the
  // first opened.
  DesktopFrame* FrameInUse() const;
  // The browser window in use, which launches, the core's window stack and
  // the engine's own Browsers go to.
  DesktopFrame* BrowsingFrameInUse() const;
  // The Ohm window `browser`'s pages show in, or nullptr.
  DesktopFrame* FrameForBrowser(const Browser* browser) const;
  // The widget of that window, or nullptr.
  views::Widget* WidgetForBrowser(const Browser* browser) const;
  void FrameClosed(DesktopFrame* frame);
  // Asks `frame`'s interface to close its window, telling it whether it is
  // the last one and how the windows stack, front first. Answers false when
  // no interface can be asked.
  bool RequestClose(DesktopFrame* frame);
  // Tells `frame`'s interface what its window buttons now draw from.
  void FrameStateChanged(DesktopFrame* frame, const base::DictValue& state);
  // Brings `frame` in front of the others, restored, as a launch does.
  void BringForward(DesktopFrame* frame);
  // Brings every Ohm window in front of other apps' windows, keeping their
  // order and leaving minimized ones where they are, with `front` on top, as
  // the Mac's Window > Bring All to Front arranges them.
  void BringAllForward(DesktopFrame* front);
  // Quits Ohm, once the core approved it, as the Mac's BrowserMacQuit
  // finishes an allowed quit: every window's interface hears it is closing
  // with the others, for `reason`, so each remembers every window for the
  // next launch rather than closing its own for good, and none asks again.
  void Quit(CloseReason reason = CloseReason::kQuit);
  // A window's interface held its close and then kept the window: Ohm is no
  // longer quitting.
  void CancelQuit() { quitting_.reset(); }
  // Lets the core save what it accepted and close its session file, as Ohm
  // ends: after the last window has gone, or as Windows ends the session.
  void CloseCore();

  // A launch's links and documents, as Chromium read them from its command
  // line. Before the first window is open they wait for its interface; a
  // launch handed to the running Ohm goes to the browser window in use,
  // whose interface decides what comes forward, and the other app's window
  // that was in front then is kept for a Quick Window to open over. Answers
  // whether the launch needs nothing more, which a launch handed to the
  // running Ohm never does.
  bool OpenLaunch(std::vector<std::string> urls);
  // Takes the links and documents launches brought before `bridge`'s window
  // could open them, as {"urls", "stack"}, the windows front first. From then
  // on that window hears the next ones while it is the window in use.
  base::ListValue WindowStack() const;
  base::DictValue TakeLaunchOpens(DesktopBridge* bridge);
  base::DictValue DeferredLaunchRequests();
  void FinishDeferredLaunch(DesktopFrame* frame);
  void ShowDeferredBrowser(DesktopFrame* frame);
  // Handles a taskbar launch, holding a Quick Window for its regular context.
  bool OpenJumpTask(std::string command);
  void DeliverJumpTasks();
  bool OfferJumpTasks(const base::ListValue& choices);

  // Offers `event`, a key pressed in `frame`'s window, to the commands its
  // interface binds, at `stage`, and answers whether one ran and took it.
  // Before a page, the command's preference decides, as on the Mac: Prefer
  // Ohm runs it now, Use Both runs it on a quick second press of keys the
  // page kept, and otherwise the page sees the key and the command runs when
  // the page lets it go. The interface's own views get every command's keys
  // first but those that edit text. `receiver` names what the key went to,
  // so a press that reaches another page is that page's first.
  bool OfferKey(DesktopFrame* frame,
                const input::NativeWebKeyboardEvent& event,
                KeyStage stage,
                const void* receiver);
  // The same for a key pressed on one of `browser`'s pages.
  bool OfferKey(const Browser* browser, const input::NativeWebKeyboardEvent& event, KeyStage stage);
  // Runs Open Location in the active Ohm window a native focus request concerns.
  void FocusLocation(const Browser* browser);
  bool OfferPopupKey(content::WebContents* contents, const input::NativeWebKeyboardEvent& event);

  // Where the interface's files are and the profile its pages run in.
  const base::FilePath& interface_directory() const { return interface_directory_; }
  Profile* interface_profile() const { return interface_profile_; }

  // The interfaces that hear what the core and the engine publish.
  void AddBridge(DesktopBridge* bridge);
  void RemoveBridge(DesktopBridge* bridge);

  // What an interface asks of the core, on the contract wire. A creation the
  // first interface asks for makes the app every window shares; a later one
  // joins it. What an intent changed reaches every other interface too.
  CoreReply Create(const std::vector<uint8_t>& fingerprint, const std::vector<uint8_t>& configuration);
  CoreReply Dispatch(DesktopBridge* sender, const std::vector<uint8_t>& intent);
  CoreReply HandoffPage(DesktopBridge* sender, const std::string& page, const std::string& source,
                        const std::string& destination);
  CoreReply Query(const std::vector<uint8_t>& query);
  void CheckFilterLists(base::OnceCallback<void(ohm_status_t)> finished);
  // Applies the core's launch preference before a window opens pages.
  void ConfigurePageSpelling(bool enabled);
  // Registers Chromium's binding with the app, once, with the registration
  // the interface encoded.
  CoreReply RegisterEngine(const std::vector<uint8_t>& fingerprint, const std::vector<uint8_t>& registration);
  // A page request, answered by the page's binding at once.
  CoreReply Request(DesktopBridge* sender, const std::vector<uint8_t>& request);
  // Answers the page's zoom and starts reporting changes while it lives.
  std::optional<double> ObservePageZoom(const std::string& page);
  void ReportPageZoom(const std::string& page, double factor);
  CoreReply InstallPageBridge(DesktopBridge* sender,
                              const std::string& page,
                              const std::string& bridge);
  CoreReply ApplyPageCosmetics(DesktopBridge* sender,
                               const std::string& page,
                               const std::string& frame,
                               const std::string& filters);
  CoreReply PickPageElement(DesktopBridge* sender,
                            const std::string& page,
                            const std::string& frame,
                            const std::string& command,
                            const std::string& options);
  void RunReaderMode(DesktopBridge* sender,
                     ReaderModeAction action,
                     const std::string& page,
                     const std::string& document_key,
                     base::OnceCallback<void(base::Value)> reply);
  // The engine canceled the navigation. The window asks the core whether the
  // initiating document can hand the destination to the system.
  void RequestExternalApplication(content::WebContents* contents, const GURL& url,
                                  const std::optional<url::Origin>& origin,
                                  content::WeakDocumentPtr initiator);
  bool FinishExternalApplication(DesktopBridge* sender, const std::string& request,
                                 const GURL& approved_url);
  void ForgetExternalApplication(DesktopBridge* sender);
  CoreReply AnswerLogin(DesktopBridge* sender, const std::string& choice);
  bool LoginManagementEnabled() const;
  bool LoginFilesEnabled() const;
  CoreLibrary* LoginFileAccess(DesktopBridge* sender, uint64_t* session, bool require_active);
  void ReplaceEngineAutofillPage(content::WebContents* contents);
  CoreReply ListLogins(DesktopBridge* sender, const std::string& space, std::string_view filter);
  void ManageLogins(DesktopBridge* sender, PasswordAction action, std::string selection, LoginActionDone done);
  bool CardsEnabled() const;
  CoreReply ManageCards(DesktopBridge* sender);
  bool AddressesEnabled() const;
  CoreReply ManageAddresses(DesktopBridge* sender);
  uint64_t LoginManagementSession(const std::string& window);
  std::optional<std::string> LoginUnlockName(const std::string& window,
                                            const std::string& space,
                                            const std::string& request);
  bool AttestLoginUnlock(const std::string& window, const std::string& space,
                         const std::string& request);
  void ObserveLoginInput(DesktopBridge* sender,
                         const blink::WebInputEvent& event,
                         input::InputEventSource source);
  bool LoginDevelopmentEnabled() const { return !login_source_.empty(); }
  // Whether the visible document has had a vault secret sent to its renderer.
  bool HasFilledLogin(content::WebContents& contents) const;
  // Opening DevTools exposes the whole document to its own frontend. A
  // document that received a vault secret stays closed to inspection.
  bool CanOpenInspector(const DesktopBridge* sender, content::WebContents& contents) const;
  // Restores the session file's recovery checkpoint (ohm_app_restore),
  // which only a launch whose core could not open its session may do: no
  // app has the storage directory open then.
  CoreReply RestoreSession(const std::vector<uint8_t>& fingerprint, const std::vector<uint8_t>& configuration);
  // The surface embed identity of `page`'s contents, which the interface's
  // <embed> names, or empty when the engine has no contents for it. `sender`
  // embeds it, so what concerns the page reaches the window showing it.
  std::string EmbedPage(DesktopBridge* sender, const std::string& page);
  std::string InspectorSurface(DesktopBridge* sender, const std::string& page);
  // Captures the part of this interface that shows the page's navigation failure.
  void CaptureFailure(base::WeakPtr<DesktopBridge> sender, const std::string& page,
                      const gfx::Rect& area, base::OnceCallback<void(CoreReply)> done);
  base::Value SidePanelForPage(DesktopBridge* sender, const std::string& page);
  bool OpenSidePanel(DesktopBridge* sender, const std::string& page, const std::string& extension);
  void CloseSidePanel(DesktopBridge* sender, const std::string& page, const std::string& extension);

  // Claims the core's question about a download's destination for the window
  // that asks first; false when another window already answers it.
  bool ClaimDownloadPrompt(const std::string& prompt, DesktopBridge* claimant) {
    return claimed_download_prompts_.emplace(base::ToLowerASCII(prompt), claimant).second;
  }
  // Lets go of the questions `claimant` claimed, as its window goes or its
  // interface stops answering, so another window can answer them.
  void ReleaseDownloadPrompts(DesktopBridge* claimant) {
    std::erase_if(claimed_download_prompts_, [claimant](const auto& claim) { return claim.second == claimant; });
  }

  // Chromium asked for something Ohm does not offer here; the window showing
  // `contents`, the page that asked, says so, or else the window in use.
  void ShowUnavailable(UnavailableFeature feature, content::WebContents* contents = nullptr);
  // A notice in the window in use, of `kind` "link" or "confirmation", as
  // Chromium's toasts are on the Mac.
  void ShowNotice(const std::string& message, const std::string& kind);
  // Returns whether the page's window has a live bridge to receive the message.
  bool PresentForPage(const engine::Guid& page_id,
                      const engine::EnginePresentation& presentation);

  // The interface that embeds `contents`, an engine page, or nullptr.
  DesktopBridge* BridgeShowing(content::WebContents* contents) const;
  // The contents of a page `bridge`'s window embeds: `page`, or with no page
  // named, the one that has the keyboard. Nullptr when the window shows no
  // such page.
  content::WebContents* PageShownBy(const DesktopBridge* bridge, const std::string& page) const;
  // Alt was pressed and let go on its own in `frame`'s window, which opens
  // its interface's app menu.
  void ShowAppMenu(DesktopFrame* frame);

  // EngineBinding::Shell:
  std::optional<EngineBinding::WindowPlacement> ReserveWindow(const std::string& profile, bool own_window) override;
  void PresentWindow(const EngineBinding::WindowPlacement& placement, bool focused) override;
  void ReleasePage(const std::string& page) override;
  void DockInspector(const std::string& page, content::WebContents* frontend) override;
  void ReleaseProfile(const std::string& profile) override;
  void RetractSidePanels(Profile* profile, const std::string& extension, std::optional<int> tab) override;

 private:
  friend class base::NoDestructor<DesktopHost>;

  DesktopHost();
  ~DesktopHost() override;

  // The core published changes of its own: drained on the UI thread's next
  // turn and sent to every interface.
  static void OHM_CALL Wake(void* context);
  void DrainSoon();
  void Drain();
  static void OHM_CALL Present(void* ui, const uint8_t* presentation, size_t length);
  void PresentPeek(const engine::PeekRequested& peek, std::vector<uint8_t> bytes);
  void PresentWebNotification(const engine::WebNotificationPosted& posted, const std::vector<uint8_t>& bytes);
  CoreReply RequestFromHost(const std::vector<uint8_t>& request);
  CoreReply StartPageOutput(DesktopBridge* sender,
                            const engine::Guid& page,
                            const engine::Guid& output,
                            const std::vector<uint8_t>& request);
  void PresentPageOutput(const engine::Guid& page,
                         const engine::Guid& output,
                         const std::vector<uint8_t>& bytes,
                         engine::EnginePresentation refused);
  bool CanReadPageOutput(EnginePage& page) const;
  bool InstallContentScript(EnginePage& page, const engine::AddContentScript& request);
  EnginePage* PageOwnedBy(DesktopBridge* sender, const std::string& page);
  void DismissSidePanel(const std::string& page);
  void SidePanelChanged(EnginePage& page);

  class SidePanel;
  std::map<std::string, std::unique_ptr<SidePanel>> side_panels_;

  void InstallLogin(EnginePage& page, DesktopFrame* frame);
  void ReceiveLoginReport(const engine::ContentMessagePosted& report);
  void PresentLogin(DesktopBridge* sender, EnginePage& page,
                    const engine::ContentFrame& frame, const CoreReply& reply);
  void UpdateLoginPage(const engine::Guid& page, LoginLifecycle change);
  void ClearLogin(DesktopBridge* sender, LoginLifecycle change);
  void ClearLogin(const std::string& window, DesktopBridge* sender, LoginLifecycle change);
  DesktopFrame* LoginFrame(const EnginePage& page, DesktopBridge* sender, bool require_active = true) const;
  bool EvaluateLogin(EnginePage& page,
                     const engine::ContentFrame& frame,
                     std::string source,
                     std::optional<engine::Guid> save_choice = std::nullopt,
                     std::optional<LoginFillRevision> fill_revision = std::nullopt);
  void ExpireLoginOffer(const engine::Guid& page);
  ohm_status_t DeliverLogin(DesktopBridge* sender, const engine::Guid& choice, bool card_verified = false);
  CoreReply VerifyCardFill(DesktopBridge* sender, const engine::Guid& choice);
  void CardVerificationFinished(const std::string& window, uint64_t revision, bool verified);
  void DeliverVerifiedCard(const std::string& window, DesktopBridge* sender);
  void SettleLogin(const engine::ContentScriptEvaluated& result);
  void HoldLoginKeys(const engine::Guid& page,
                     const engine::ContentFrame& frame,
                     const std::string& form,
                     bool hold);
  // Sends a batch of changes to every interface but `except`.
  void Publish(const CoreReply& batch, DesktopBridge* except);
  class FilterUpdater;
  class PageSpelling;
  // Adds `frame` and shows it, in front of the others when `activates`.
  DesktopFrame* AddFrame(std::unique_ptr<DesktopFrame> frame, bool activates);
  // The private window, while it is open.
  DesktopFrame* PrivateFrame() const;
  // The interface showing `frame`'s window, or nullptr before it loads.
  DesktopBridge* BridgeFor(const DesktopFrame* frame) const;
  // Where a Quick Window opens: centred over `requester`, or over `source`,
  // another app's window, moved along from any Quick Window already there as
  // the Mac cascades them, and kept on the display it opens on.
  gfx::Rect QuickWindowBounds(const DesktopFrame* requester, gfx::AcceleratedWidget source) const;
  // The command `bridge`'s window binds `event`'s keys to, or nullptr.
  static const Shortcut* ShortcutFor(const DesktopBridge& bridge, const input::NativeWebKeyboardEvent& event);

  // A press of a Use Both command's keys that a focused page saw first: the
  // command, the event's own time, what it went to and the window it was
  // pressed in. Chromium hands a press the page lets go back as the same
  // event, and a press the page keeps never comes back.
  struct KeptPress {
    std::string command;
    base::TimeTicks timestamp;
    // Only compared, never followed.
    uintptr_t receiver = 0;
    std::string window;
  };
  // Whether `event` runs `shortcut`'s command before the page sees it.
  bool RunsBeforePage(DesktopBridge& bridge,
                      const Shortcut& shortcut,
                      const input::NativeWebKeyboardEvent& event,
                      const void* receiver);
  // Whether a press a page let go is one whose second press already ran its
  // command; any other press it let go is no longer kept.
  bool PageLetGo(const input::NativeWebKeyboardEvent& event);
  // Shows the kept press's window how to run its command instead.
  void ShowKeptHint();
  // Forgets the kept press, and puts away the hint it showed.
  void ForgetKeptPress();
  // The browser windows' identities, front first: the windows the core knows,
  // never the private window or a Quick Window.
  // Hands the launches' links and documents to the window in use once its
  // interface takes them.
  void DeliverLaunchOpens();
  void DeferBrowserForLaunch();
  bool HasDeferredBrowser() const;

  bool started_ = false;
  base::FilePath interface_directory_;
  raw_ptr<Profile> interface_profile_ = nullptr;
  std::unique_ptr<CoreLibrary> core_;
  std::unique_ptr<FilterUpdater> filter_updater_;
  std::unique_ptr<PageSpelling> page_spelling_;
  uint64_t app_ = 0;
  uint64_t engine_ = 0;
  struct PendingPageOutput {
    raw_ptr<DesktopBridge> sender;
    engine::Guid page;
    uint64_t navigation;
  };
  std::map<engine::Guid, PendingPageOutput> pending_page_outputs_;
  struct PendingExternalApplication {
    std::string request;
    std::string page;
    GURL url;
    content::WeakDocumentPtr source;
    uint64_t navigation;
  };
  std::map<DesktopBridge*, PendingExternalApplication> external_applications_;
  std::map<std::string, std::string> picker_documents_;
  std::map<std::string, std::unique_ptr<DesktopLoginPage>> login_pages_;
  struct LoginWindow {
    uint64_t handle = 0;
    engine::Guid page{};
    engine::ContentFrame frame;
    uint64_t navigation = 0;
    uint64_t offer_revision = 0;
    base::TimeTicks choice_input;
    std::string held_form;
    bool has_offer = false;
    bool address_offer = false;
    bool card_offer = false;
    std::optional<engine::Guid> card_save;
    std::optional<engine::Guid> card_fill_choice;
    bool card_verified = false;
    base::ScopedClosureRunner cancel_card_verification;
    std::optional<engine::Guid> address_save;
    bool validating_save = false;
    base::OneShotTimer expiry;
  };
  std::map<std::string, LoginWindow> login_windows_;
  struct LoginEvaluation {
    std::string window;
    engine::Guid page;
    engine::ContentFrame frame;
    uint64_t navigation;
    std::optional<engine::Guid> save_choice;
    std::optional<LoginFillRevision> fill_revision;
  };
  std::map<engine::Guid, LoginEvaluation> login_replies_;
  base::FilePath login_test_root_;
  std::string login_source_;
  std::atomic<bool> drain_posted_{false};
  std::vector<std::unique_ptr<DesktopFrame>> frames_;
  std::set<raw_ptr<DesktopBridge>> bridges_;
  std::optional<KeptPress> kept_press_;
  // A kept press whose second press already ran its command, should the page
  // let it go after all.
  std::optional<base::TimeTicks> answered_press_;
  // The window showing the kept press's hint, or empty.
  std::string hint_window_;
  base::OneShotTimer hint_timer_;
  // Each claimed download destination question, by prompt, and the window's
  // bridge that answers it.
  std::map<std::string, raw_ptr<DesktopBridge>> claimed_download_prompts_;
  // Links and documents launches brought that no window has opened yet.
  std::vector<std::string> launch_opens_;
  // The interfaces that took the launches' opens, which hear the next ones.
  std::set<raw_ptr<DesktopBridge>> open_receivers_;
  bool pending_quick_window_ = false;
  size_t deferred_urls_ = 0;
  std::optional<bool> deferred_quick_window_;
  bool jump_list_written_ = false;
  bool launches_private_ = false;
  bool has_opened_regular_window_ = false;
  // Another app's window that was in front when the last launch handed to the
  // running Ohm arrived, which a Quick Window for its link opens over.
  gfx::AcceleratedWidget launch_source_ = gfx::kNullAcceleratedWidget;
  // The interface that embeds each page, by the page's identity.
  std::map<std::string, raw_ptr<DesktopBridge>> embedders_;
  std::map<std::string, base::WeakPtr<content::WebContents>> docked_inspectors_;
  // Why every window is closing with the others, while Ohm quits.
  std::optional<CloseReason> quitting_;
  // Hears Chromium end as Windows ends the session.
  base::CallbackListSubscription closing_all_browsers_;
};

}  // namespace ohm

#endif  // CHROME_BROWSER_UI_OHM_OHM_DESKTOP_HOST_H_
