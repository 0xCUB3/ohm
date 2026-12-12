#ifndef CHROME_BROWSER_UI_OHM_OHM_DESKTOP_UI_H_
#define CHROME_BROWSER_UI_OHM_OHM_DESKTOP_UI_H_

#include <cstdint>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include "base/files/file_path.h"
#include "base/functional/callback_helpers.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/task/cancelable_task_tracker.h"
#include "base/values.h"
#include "chrome/browser/ui/ohm/ohm_core_library.h"
#include "chrome/browser/ui/ohm/ohm_desktop_host.h"
#include "content/public/browser/render_widget_host.h"
#include "content/public/browser/render_widget_host_observer.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/browser/web_ui_controller.h"
#include "content/public/browser/web_ui_message_handler.h"
#include "content/public/browser/webui_config.h"
#include "content/public/common/url_constants.h"
#include "ui/gfx/geometry/rect.h"
#include "ui/gfx/geometry/rect_f.h"
#include "ui/views/view_tracker.h"

namespace net {
struct RedirectInfo;
}

namespace network {
class SimpleURLLoader;
namespace mojom {
class URLResponseHead;
}
}  // namespace network

class Browser;
class GURL;

namespace extensions {
class Extension;
}

namespace url {
class Origin;
}

namespace ohm {

// Where Ohm's desktop interface runs.
inline constexpr char kOhmDesktopHost[] = "ohm-desktop";
inline constexpr char kOhmDesktopURL[] = "chrome://ohm-desktop/";

class OhmDesktopUI;
class InterfaceMenu;

class OhmDesktopUIConfig : public content::DefaultWebUIConfig<OhmDesktopUI> {
 public:
  OhmDesktopUIConfig() : DefaultWebUIConfig(content::kChromeUIScheme, kOhmDesktopHost) {}
};

// Ohm's interface: the files of its bundle, read from beside the engine so
// a change to the interface needs no new engine, and its bridge to the core.
// The interface embeds the window's pages itself, with surface embeds.
class OhmDesktopUI : public content::WebUIController {
 public:
  explicit OhmDesktopUI(content::WebUI* web_ui);
  OhmDesktopUI(const OhmDesktopUI&) = delete;
  OhmDesktopUI& operator=(const OhmDesktopUI&) = delete;
  ~OhmDesktopUI() override;

 private:
  WEB_UI_CONTROLLER_TYPE_DECL();
};

// The interface's bridge to the core and the engine. A call is
// chrome.send("ohmKernel", [id, op, ...arguments]); its answer arrives as
// ohmKernelReply(id, status, bytes). What the core changes on its own, and
// what another window's intent changed, arrives as ohmKernelChanges(status,
// bytes), and what the engine presents as ohmEnginePresentation(bytes).
// Bytes are the contract wire format, base64 encoded; this side never reads
// them. The window's own state arrives as ohmWindowState(state), a key
// bound to one of the interface's commands as ohmShortcut(command), a page
// keeping the keys of a command that runs on a second press as
// ohmPageKept(command) (empty once that is over), a request to close its
// window as ohmCloseRequested(last, stack, pages, reason), and the engine's notices
// as ohmEngineNotice(message, kind) and ohmUnavailable(feature). The
// interface's context menus run as Windows' own (the op "menu"), a page's
// certificate shows in the system's certificate dialog (the op "certificate"),
// and the search engine's suggestions download as on the Mac ("fetchText").
// Filter list checks ("checkFilterLists") carry no addresses or bodies. A
// precision touchpad's scroll over the interface arrives with the phases the
// system gave it, which the page's wheel events leave out, as
// ohmWheel(phase, momentumPhase, deltaX, deltaY, x, y, seconds): the
// phases are blink::WebMouseWheelEvent's flags, the deltas follow the DOM's
// wheel event, and the place and deltas are in CSS pixels. An extension's
// button runs its action for a page, opening the extension's popup beside the
// button as Chromium opens it from its toolbar (the op "runExtension"). A
// locked Space asks Windows Hello whether the device's owner is there, over
// the window that asks (the op "verifyOwner"), as the Mac asks
// LocalAuthentication.
//
// A page's context menu is the interface's to draw, as the Mac puts Ohm's
// rows around Chromium's: it arrives as ohmPageMenu(token, page, params,
// items), with params.isMainFrame identifying a main-frame menu and
// Chromium's rows each with a token of their own. The interface
// answers with the op "pageMenu" (token, and the chosen row's token or empty
// for none), which runs the row in Chromium. Alt pressed and let go on its own
// arrives as ohmShortcut("showAppMenu"). The op "editPage" runs an edit
// command (undo, redo, cut, copy, paste, pasteAsPlainText, delete, selectAll)
// in a page the window shows, the one named or else the one with the
// keyboard. The window op "fullscreen" toggles the window's full screen,
// answering {"fullscreen"}, and "bringAllToFront" brings every Ohm window
// forward, this one on top.
// The op "pageZoom" reads the page's zoom factor and subsequent changes are
// heard as ohmPageZoomChanged(page, factor).
//
// Links and documents other apps hand Ohm arrive at the browser window in
// use as ohmOpenExternal(urls, stack) once its interface has taken the ones
// a launch brought (the op "launchOpens").
//
// A window is of a kind, which `hello` answers as "kind": "browser",
// "private", "quick" or "blank". The private window opens addresses in new
// tabs. Once its session starts, "windowOpens" takes the addresses the
// window queued, and later ones arrive as ohmOpenAddresses(urls).
// A Quick Window shows its opener's request in "quick", and a blank window
// names the Space it borrows in "blank": {spaceId, profileId}. The op
// "window" opens them: "private" with an optional address, which brings the
// one private window forward or opens it, and "quick" with the request, and
// "app" for a link another app handed Ohm, answering {"window"}.
// The action "blank" takes the borrowed Space ID and profile ID. A browser
// window's interface, and the private window's, keep the shell told which of
// their Spaces holds each profile (the op "placements", {profile: space}),
// which places the windows the engine opens for itself, such as a page's
// popup, as the core's EngineWindowPlacement places them on the Mac. Whether Ohm is the default browser
// is Windows' to say (the op "defaultBrowser") and the person's to choose in
// Windows' Settings, which the op "openDefaultApps" opens on Ohm's page. An
// installed Ohm reads its update settings ("updateSettings") and feeds
// ("updateFeed"), and installs an update ("installUpdate"), whose download is
// heard as ohmUpdateProgress(received, total), and the launch after it
// reports how it went ("updateReport").
//
// Quitting is the core's to approve, as on the Mac: the interface asks the
// core (PrepareToQuit) and then the op "quit" closes every window, each
// hearing ohmCloseRequested with the reason "quit". A window the person
// closes hears the reason "window", and one closing for an update "update".
//
// The system's file dialogs run over the window: Open for documents
// ("openFiles" for several or "openFile" for one, with the same title and
// filters), Save As for bytes the interface made ("saveFile") and a
// folder ("chooseFolder"). A page prints through Chromium's print preview
// ("printPage", the page named or else the one with the keyboard), and the
// clipboard's text is read for Paste and Go ("readClipboardText"). A launch
// whose core could not open its session reads its recovery checkpoint
// ("sessionRecovery"), restores it ("restoreSession", with the fingerprint
// and the encoded AppConfiguration, as ohm_app_restore takes them) and
// shows the session's folder ("showSavedFiles").
class DesktopBridge : public content::WebUIMessageHandler,
                      public content::RenderWidgetHost::InputEventObserver,
                      public content::RenderWidgetHostObserver,
                      public content::WebContentsObserver {
 public:
  DesktopBridge();
  DesktopBridge(const DesktopBridge&) = delete;
  DesktopBridge& operator=(const DesktopBridge&) = delete;
  ~DesktopBridge() override;

  // The window this interface shows: its frame's, or before the frame is
  // known, the one its address names.
  std::string Window();
  // The keys this window's interface binds to its commands now.
  const std::vector<Shortcut>& shortcuts() const { return shortcuts_; }
  bool OwnsExtensionPopup(const content::WebContents* contents) const { return popup_contents_.get() == contents; }
  bool receives_addresses() const { return receives_addresses_; }
  bool receives_taskbar_commands() const { return receives_taskbar_commands_; }
  // The Space of this window that holds the profile `profile`, as its
  // interface last said, or nothing.
  std::optional<std::string> SpaceFor(const std::string& profile) const;

  void Changes(const CoreReply& batch);
  void Presentation(const std::vector<uint8_t>& presentation,
                    std::optional<gfx::RectF> link_bounds = std::nullopt);
  void PageZoomChanged(const std::string& page, double factor);
  void SidePanelsChanged();
  void LinkPull(base::DictValue report);
  void LoginOffer(const std::string& page,
                  double zoom,
                  const std::string& redacted_json);
  void LoginKey(const std::string& action);
  void Unavailable(int feature);
  void Notice(const std::string& message, const std::string& kind);
  void WindowState(const base::DictValue& state);
  void RunCommand(const std::string& command);
  void RunPageZoomStep(const std::string& page, bool zoom_in);
  void ReplaceEngineAutofillPage(const std::string& page, bool empty);
  void HistorySwipe(const std::string& page, float progress, bool complete);
  void PageKept(const std::string& command);
  // The window was asked to close, for `reason` (CloseReasonName); `stack`
  // is the windows' identities, front first, and `pages` the pages it shows.
  // The interface answers with the window op "close", or holds the close
  // while it asks the person ("holdClose") and then closes or keeps the
  // window ("cancelClose").
  void CloseRequested(bool last, base::ListValue stack, base::ListValue pages, std::string_view reason);
  // Links and documents another app handed Ohm, which this window opens
  // where the core places them; `stack` is the windows' identities, front
  // first.
  void OpenExternal(base::ListValue urls, base::ListValue stack);
  void OfferExternalApplication(const std::string& request, const std::string& page,
                                const GURL& url, const url::Origin& origin);
  // Addresses this window opens in new tabs, as the private window opens
  // Open Page in Private Window's.
  void OpenAddresses(base::ListValue urls);
  // Chromium's context menu for `page`, which this window embeds, for the
  // interface to draw with Ohm's rows; the interface answers with the op
  // "pageMenu" (see ohm_page_menu.h).
  void PageMenu(int token, const std::string& page, base::DictValue params, base::ListValue items);

  // content::WebUIMessageHandler:
  using content::WebUIMessageHandler::IsJavascriptAllowed;
  void RegisterMessages() override;
  void OnJavascriptAllowed() override;
  void OnJavascriptDisallowed() override;
  void PrimaryPageWillBeDeactivated(content::Page&) override;

  // content::RenderWidgetHost::InputEventObserver:
  void OnInputEvent(const content::RenderWidgetHost& host,
                    const blink::WebInputEvent& event,
                    InputEventSource source) override;

  // content::RenderWidgetHostObserver:
  void RenderWidgetHostDestroyed(content::RenderWidgetHost* host) override;

 private:
  void OnCall(const base::ListValue& arguments);
  CoreReply Answer(const std::string& op, const base::ListValue& arguments);
  void Reply(const base::Value& id, const CoreReply& reply);
  // Where the file of the download the core asks about goes, answered later
  // as {"path": …} (null when the person cancels or no folder takes it), or
  // {"taken": true} when another window already answers it. It goes into
  // `directory`, the Space's own folder, when that is an absolute path, and
  // otherwise into the device's Downloads folder.
  void ResolveDownloadDestination(base::Value id, const std::string& prompt, const std::string& suggested,
                                  bool asks, const std::string& directory);
  void AnswerDownloadDestination(base::Value id, base::FilePath path);
  // Asks for documents to open in the system's Open dialog over this window,
  // titled `title`, offering the files `filters` describes as JSON,
  // [{"description", "extensions": ["html", …]}]. Answered later as
  // {"urls"}, their file addresses, empty when the person cancels.
  void OpenFiles(base::Value id, const std::string& title, const std::string& filters, bool multiple);
  // Asks where to save `bytes` in the system's Save As dialog, suggesting
  // `suggested` in the Downloads folder as a file of `extension`, which
  // `description` names, then writes them there whole. Answered later as
  // {"saved", "path"}: the path written, or with nothing saved, null when the
  // person cancelled and the chosen path when the write failed.
  void BeginPasswordFile(base::Value id, const std::string& space, std::string selection, bool importing);
  CoreLibrary* CurrentPasswordFile(const engine::Guid& space,
                                   const engine::Guid& profile,
                                   bool importing,
                                   uint64_t* session);
  void ChoosePasswordFile(const engine::Guid& space, const engine::Guid& profile,
                          std::string name, std::string selection, bool importing);
  void CommitPasswordImport(base::Value id, const std::string& review, std::string rows);
  void ComparePasswordImport(base::Value id, const std::string& review, const std::string& account);
  void CancelPasswordFile(bool document_closing = false);
  void EndPasswordFile(const CoreReply& reply);
  void SaveFile(base::Value id,
                const std::string& suggested,
                const std::string& description,
                const std::string& extension,
                std::vector<uint8_t> bytes);
  // Asks for a folder in the system's dialog, titled `title`, starting in
  // `start` or the Downloads folder. Answered later as {"path"}, null when
  // the person cancels.
  void ChooseFolder(base::Value id, const std::string& title, const std::string& start);
  // Answers {"text"}: the clipboard's text, empty when it holds none.
  void ReadClipboardText(base::Value id);
  // Answers how the last install went (DesktopUpdates::InstallReport), as
  // {"result": "none" | "installed" | "failed"}, a failure with
  // {"fromVersion", "log"}.
  void UpdateReport(base::Value id);
  // Answers {"directory", "checkpoint"}: the folder the core keeps the
  // session in, and when its recovery checkpoint was saved, in milliseconds
  // since 1970, or null without one.
  void SessionRecovery(base::Value id);
  // Runs the menu `items` describe at `x`, `y` in the interface, as Windows'
  // own context menus run, answered later as the chosen item's id or null.
  void ShowMenu(base::Value id, const std::string& items, double x, double y);
  void AnswerMenu(base::Value id, std::optional<std::string> chosen);
  // Asks Windows Hello, over this window, to verify the device's owner for
  // `reason`, answered later as {"result"}: "verified", "canceled" (the person
  // dismissed it or ran out of tries), "busy" (another verification is up),
  // or "unavailable" (no Windows Hello, or it is not set up or allowed).
  void VerifyOwner(base::Value id, std::string reason, std::string space, std::string request);
  void AnswerOwner(base::Value id, std::string_view result);
  // Answers {"state"}: whether Windows opens links in Ohm (see
  // DefaultBrowserState).
  void CheckDefaultBrowser(base::Value id);
  // Opens Windows' Default apps settings on Ohm's page; answers OK once
  // they opened.
  void OpenDefaultApps(base::Value id);
  // Answers this installed build's {"version", "build", "channel",
  // "feedBase"}, or fails where Ohm isn't installed.
  void UpdateSettings(base::Value id);
  // Answers {"text"}: the update feed `name` from the folder the installed
  // build's feeds are in, or null when it didn't arrive.
  void UpdateFeed(base::Value id, const std::string& name);
  // Downloads, checks and runs the installer at `url`, `length` bytes long
  // and signed with `signature` (base64), answering {"result"} or {"result",
  // "reason"} (DesktopUpdates::Outcome). Ohm quits for the installer.
  void InstallUpdate(base::Value id, const std::string& url, const std::string& length,
                     const std::string& signature);
  void UpdateProgress(int64_t received, int64_t total);
  // Fetches search suggestions over HTTPS, without credentials or cache.
  void FetchText(base::Value id, const std::string& address);
  void FetchRedirected(int fetch,
                       const GURL& url_before_redirect,
                       const net::RedirectInfo& redirect,
                       const network::mojom::URLResponseHead& head,
                       std::vector<std::string>* removed_headers);
  void FetchDownloaded(int fetch, base::FilePath file);
  void AnswerFetch(int fetch, std::optional<std::string> text);
  // Runs the action of the extension `extension_id` for the page `page_id`,
  // as a click on its button in Chromium's toolbar does, and opens its popup
  // beside `anchor`, the button's place in the interface in CSS pixels.
  // Answers {"ran", "popup", "panel"}: whether the action ran, and whether it
  // opened its popup or asked for its side panel.
  CoreReply RunExtension(const std::string& extension_id,
                         const std::string& page_id,
                         const std::string& profile_id,
                         const gfx::Rect& anchor);
  bool ShowExtensionPopup(Browser* browser, const extensions::Extension& extension,
                          const GURL& url, const gfx::Rect& anchor);
  void CloseExtensionPopup();
  class WebToast;
  void ShowWebToast(base::Value id, const base::ListValue& arguments);
  void FinishWebToast(const std::string& token, bool clicked);
  std::map<std::string, std::unique_ptr<WebToast>> web_toasts_;
  // An invisible view at `rect` in the interface, which an extension's popup
  // points at.
  views::View* PopupAnchor(const gfx::Rect& rect);

  // One fetch under way: the call it answers and its loader.
  struct Fetch {
    Fetch();
    Fetch(Fetch&&);
    Fetch& operator=(Fetch&&);
    ~Fetch();
    base::Value id;
    std::unique_ptr<network::SimpleURLLoader> loader;
  };

  std::vector<Shortcut> shortcuts_;
  bool receives_addresses_ = false;
  bool receives_taskbar_commands_ = false;
  // The Space holding each profile, by profile, in the binding's capitals.
  std::map<std::string, std::string> spaces_by_profile_;
  // The menu running now, or null.
  std::unique_ptr<InterfaceMenu> menu_;
  // Hears the interface's own widget, whose touchpad phases go to the
  // interface, or stops hearing it.
  void ObserveWidget(content::RenderWidgetHost* host);

  // Where the last extension popup points, in the interface's view.
  views::ViewTracker popup_anchor_;
  base::WeakPtr<content::WebContents> popup_contents_;
  std::string popup_extension_;
  // The interface's widget whose input this bridge hears, or null.
  raw_ptr<content::RenderWidgetHost> observed_widget_ = nullptr;
  // The fetches under way, by the number each was given.
  std::map<int, Fetch> fetches_;
  int next_fetch_ = 0;
  bool password_action_pending_ = false;
  // The native password panel can finish after its interface has reloaded.
  base::WeakPtrFactory<DesktopBridge> lifetime_factory_{this};
  // Invalidated when the current interface document can no longer receive replies.
  enum class PasswordFilePhase { kIdle, kWorking, kPicking, kCancellingPicker, kWritingExport };
  PasswordFilePhase password_file_phase_ = PasswordFilePhase::kIdle;
  std::optional<base::Value> password_file_request_;
  std::vector<base::Value> password_file_cancellations_;
  struct PasswordImport {
    engine::Guid space;
    engine::Guid review;
  };
  std::optional<PasswordImport> password_import_;
  base::ScopedClosureRunner password_import_panel_;
  base::ScopedClosureRunner password_file_verification_;
  base::CancelableTaskTracker password_file_tasks_;
  base::WeakPtrFactory<DesktopBridge> password_file_factory_{this};
  base::WeakPtrFactory<DesktopBridge> weak_factory_{this};
};

}  // namespace ohm

#endif  // CHROME_BROWSER_UI_OHM_OHM_DESKTOP_UI_H_
