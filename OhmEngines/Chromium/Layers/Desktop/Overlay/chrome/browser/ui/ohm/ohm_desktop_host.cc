#include "chrome/browser/ui/ohm/ohm_desktop_host.h"

#include <algorithm>
#include <cmath>
#include <functional>
#include <memory>
#include <set>
#include <utility>

#include "base/auto_reset.h"
#include "base/base_paths.h"
#include "base/command_line.h"
#include "base/containers/adapters.h"
#include "base/containers/span.h"
#include "base/environment.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/logging.h"
#include "base/memory/raw_ref.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/path_service.h"
#include "base/scoped_observation.h"
#include "base/strings/escape.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_util.h"
#include "base/strings/utf_string_conversions.h"
#include "base/task/bind_post_task.h"
#include "base/task/sequenced_task_runner.h"
#include "base/task/thread_pool.h"
#include "base/uuid.h"
#include "build/build_config.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/devtools/devtools_toggle_action.h"
#include "chrome/browser/devtools/devtools_window.h"
#include "chrome/browser/extensions/extension_view.h"
#include "chrome/browser/extensions/extension_view_host.h"
#include "chrome/browser/extensions/extension_view_host_factory.h"
#include "chrome/browser/lifetime/application_lifetime_desktop.h"
#include "chrome/browser/lifetime/browser_shutdown.h"
#include "chrome/browser/picture_in_picture/picture_in_picture_window_manager.h"
#include "chrome/browser/platform_util.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/profiles/profile_manager.h"
#include "chrome/browser/profiles/profile_manager_observer.h"
#include "chrome/browser/spellchecker/spellcheck_service.h"
#include "chrome/browser/shell_integration.h"
#include "chrome/browser/ui/browser.h"
#include "chrome/browser/ui/ohm/ohm_chrome_hooks.h"
#include "chrome/browser/ui/ohm/ohm_desktop_frame.h"
#include "chrome/browser/ui/ohm/ohm_desktop_screen_sharing.h"
#include "chrome/browser/ui/ohm/ohm_desktop_ui.h"
#include "chrome/browser/ui/ohm/ohm_desktop_updates.h"
#include "chrome/browser/ui/ohm/ohm_engine_browsers.h"
#include "chrome/browser/ui/ohm/ohm_engine_content.h"
#include "chrome/browser/ui/ohm/ohm_engine_extensions.h"
#include "chrome/browser/ui/ohm/ohm_engine_notifications.h"
#include "chrome/browser/ui/ohm/ohm_engine_page.h"
#include "chrome/browser/ui/ohm/ohm_engine_profiles.h"
#include "chrome/browser/ui/ohm/ohm_page_menu.h"
#include "chrome/browser/ui/ohm/ohm_permission_prompt.h"
#include "chrome/browser/ui/startup/startup_tab.h"
#include "chrome/browser/ui/startup/startup_tab_provider.h"
#include "chrome/browser/ui/tabs/tab_strip_model.h"
#include "chrome/browser/ui/toasts/api/toast_id.h"
#include "chrome/common/chrome_switches.h"
#include "chrome/common/webui_url_constants.h"
#include "chrome/install_static/install_modes.h"
#include "components/input/input_event_source.h"
#include "components/input/native_web_keyboard_event.h"
#include "components/password_manager/core/common/password_manager_pref_names.h"
#include "components/password_manager/content/common/web_ui_constants.h"
#include "components/prefs/pref_service.h"
#include "components/sessions/content/session_tab_helper.h"
#include "components/spellcheck/browser/pref_names.h"
#include "components/surface_embed/browser/surface_embed_handle.h"
#include "components/viz/common/frame_sinks/copy_output_result.h"
#include "components/zoom/zoom_observer.h"
#include "content/public/browser/browser_task_traits.h"
#include "content/public/browser/browser_thread.h"
#include "content/public/browser/ohm_link_pull.h"
#include "content/public/browser/ohm_surface_history_swipe.h"  // nogncheck
#include "content/public/browser/ohm_surface_wheel_zoom.h"  // nogncheck
#include "content/public/common/drop_data.h"
#include "content/public/browser/devtools_agent_host.h"
#include "content/public/browser/global_request_id.h"
#include "content/public/browser/surface_embed_connector.h"
#include "content/public/browser/document_user_data.h"
#include "content/public/browser/host_zoom_map.h"
#include "content/public/browser/media_player_id.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/navigation_throttle.h"
#include "content/public/browser/navigation_throttle_registry.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/render_widget_host.h"
#include "content/public/browser/render_widget_host_observer.h"
#include "content/public/browser/render_widget_host_view.h"
#include "content/public/browser/video_picture_in_picture_window_controller.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/browser/web_contents_user_data.h"
#include "content/public/browser/webui_config_map.h"
#include "content/public/browser/weak_document_ptr.h"
#include "content/public/common/url_constants.h"
#include "extensions/browser/extension_host_observer.h"
#include "net/base/load_flags.h"
#include "net/base/net_errors.h"
#include "net/http/http_request_headers.h"
#include "net/http/http_response_headers.h"
#include "net/http/http_status_code.h"
#include "net/http/http_util.h"
#include "net/url_request/redirect_info.h"
#include "services/network/public/cpp/resource_request.h"
#include "services/network/public/cpp/shared_url_loader_factory.h"
#include "services/network/public/cpp/simple_url_loader.h"
#include "services/network/public/mojom/url_response_head.mojom.h"
#include "third_party/abseil-cpp/absl/functional/overload.h"
#include "third_party/blink/public/common/input/web_input_event.h"
#include "third_party/blink/public/common/input/web_mouse_event.h"
#include "third_party/blink/public/common/page/page_zoom.h"
#include "ui/display/display.h"
#include "ui/display/screen.h"
#include "ui/events/keycodes/keyboard_codes.h"
#include "ui/gfx/codec/png_codec.h"
#include "ui/views/controls/webview/webview.h"
#include "ui/views/widget/widget.h"
#include "url/gurl.h"
#include "url/scheme_host_port.h"
#include "url/origin.h"

#if BUILDFLAG(IS_WIN)
#include "base/i18n/win/preferred_languages.h"
#include <windows.h>

#include "chrome/browser/ui/ohm/ohm_desktop_http_authentication.h"
#include "chrome/browser/ui/ohm/ohm_engine_prompts.h"
#include "chrome/browser/win/jumplist_updater.h"
#include "chrome/install_static/install_util.h"
#include "net/base/auth.h"
#include "net/cert/cert_status_flags.h"
#include "net/ssl/ssl_info.h"
#include "ui/display/win/screen_win.h"
#endif

namespace ohm {

namespace {

// The switch that hosts Ohm, and the ones that place its parts in development.
constexpr char kHostSwitch[] = "ohm-control-plane";

#if BUILDFLAG(IS_WIN)
constexpr char kJumpTaskSwitch[] = "ohm-jump-task";
constexpr char kJumpNewWindow[] = "newWindow";
constexpr char kJumpNewQuickWindow[] = "newQuickWindow";
constexpr char kJumpNewPrivateWindow[] = "newPrivateWindow";

// Only these commands can be delivered from a Windows shell link.
bool IsJumpTask(std::string_view command) {
  return command == kJumpNewWindow || command == kJumpNewQuickWindow || command == kJumpNewPrivateWindow;
}

bool WriteJumpList(ShellLinkItemList tasks) {
  JumpListUpdater updater(install_static::GetBaseAppId());
  return updater.BeginUpdate() && updater.AddTasks(tasks) && updater.CommitUpdate();
}
#endif
constexpr char kCoreSwitch[] = "ohm-core";
constexpr char kInterfaceSwitch[] = "ohm-interface";

constexpr char kCosmeticBridge[] = "cosmetic_filter";
constexpr char kFirstPaintBridge[] = "first_paint";
constexpr char kCosmeticHandler[] = "ohmCosmetics";
constexpr char kFirstPaintHandler[] = "ohmFirstPaint";
constexpr char kLoginHandler[] = "ohmCredentials";
constexpr char kLoginSwitch[] = "ohm-develop-login-vault";
constexpr auto kLoginInputLifetime = base::Milliseconds(750);
constexpr auto kLoginOfferLifetime = base::Seconds(45);
constexpr auto kCardVerificationLifetime = base::Seconds(60);
constexpr size_t kMaximumCosmeticAnswer = 4 * 1024 * 1024;
constexpr int64_t kMaximumFilterDownloadBytes = 15 * 1024 * 1024;  // FilterLibrary.MaximumListBytes

constexpr net::NetworkTrafficAnnotationTag kFilterListAnnotation =
    net::DefineNetworkTrafficAnnotation("ohm_filter_list_download", R"(
      semantics {
        sender: "Ohm filter lists"
        description: "Downloads the filter lists ad blocking and Super Copy use, from the addresses Ohm's catalog names and the ones the person subscribed to, as the Mac app downloads them."
        trigger: "When Ohm starts, every hour while it runs, and when the person turns on, adds or updates a list."
        data: "The list's address, and the validators of the copy Ohm already holds, so an unchanged list is not sent again."
        destination: OTHER
      }
      policy {
        cookies_allowed: NO
        setting: "Ad Blocking's level in Settings: Off asks for no lists but Super Copy's."
      })");

// A document that received a vault secret can show it in ordinary text or
// include it in a scripted copy. This follows the document into back/forward
// cache and survives same-document navigation.
class FilledLoginDocument final
    : public content::DocumentUserData<FilledLoginDocument> {
 private:
  friend class content::DocumentUserData<FilledLoginDocument>;
  explicit FilledLoginDocument(content::RenderFrameHost* frame)
      : DocumentUserData(frame) {}
  DOCUMENT_USER_DATA_KEY_DECL();
};

DOCUMENT_USER_DATA_KEY_IMPL(FilledLoginDocument);

template <typename... Presentations>
bool IsPresentation(uint32_t tag) {
  return ((tag == engine::EnginePresentation(Presentations{}).index()) || ...);
}

// Serialize arguments as data, even if they contain JavaScript punctuation
// or property names with a meaning in an object literal.
std::string JsonArgument(const base::Value& value) {
  auto json = base::WriteJson(value);
  if (!json) {
    return "null";
  }
  return "JSON.parse(" +
         base::WriteJson(base::Value(*json)).value_or("null") + ")";
}

bool IsStringList(const base::ListValue* list) {
  return list && std::ranges::all_of(*list, &base::Value::is_string);
}

bool IsLoginActivation(const blink::WebInputEvent& event,
                       input::InputEventSource source,
                       bool choosing) {
  // Only browser-delivered input can authorize a credential action. DOM events
  // in either renderer cannot reach this observer, and CDP input is marked.
  // The source of a native event may be an assistive or on-screen keyboard.
  if (source != input::InputEventSource::kBrowser ||
      (event.GetModifiers() & blink::WebInputEvent::kFromDebugger)) {
    return false;
  }
  using Type = blink::WebInputEvent::Type;
  if (event.GetType() == Type::kMouseUp ||
      (!choosing && event.GetType() == Type::kMouseDown)) {
    return static_cast<const blink::WebMouseEvent&>(event).button ==
           blink::WebMouseEvent::Button::kLeft;
  }
  if (event.GetType() == Type::kGestureTap) {
    return true;
  }
  if (event.GetType() == Type::kRawKeyDown || event.GetType() == Type::kKeyUp) {
    const auto& key = static_cast<const blink::WebKeyboardEvent&>(event);
    return key.windows_key_code == ui::VKEY_RETURN ||
           key.windows_key_code == ui::VKEY_SPACE ||
           (!choosing && key.windows_key_code == ui::VKEY_TAB);
  }
  return false;
}

bool FreshLoginInput(base::TimeTicks input) {
  return !input.is_null() && base::TimeTicks::Now() - input <= kLoginInputLifetime;
}

engine::Bytes LoginContext(const engine::Guid& page,
                           const engine::ContentFrame& frame,
                           bool trusted_input) {
  engine::WireWriter context;
  engine::Write(context, page);
  engine::Write(context, frame);
  engine::Write(context, trusted_input);
  return context.Take();
}

bool MatchesMainDocument(content::WebContents* contents,
                         const engine::ContentFrame& reported) {
  auto* frame = contents->GetPrimaryMainFrame();
  if (!reported.is_main_frame || !frame || !frame->IsRenderFrameLive() ||
      frame->IsErrorDocument()) {
    return false;
  }
  const auto id = frame->GetGlobalId();
  const std::string prefix =
      base::NumberToString(id.child_id.GetUnsafeValue()) + ":" +
      base::NumberToString(id.frame_routing_id) + ":";
  const auto& origin = frame->GetLastCommittedOrigin();
  return reported.id.starts_with(prefix) &&
         reported.id.size() == prefix.size() + 32 &&
         origin.scheme() == url::kHttpsScheme &&
         origin.scheme() == reported.protocol && origin.host() == reported.host &&
         origin.port() == reported.port;
}

// How far a Quick Window opening where another already is moves down and to
// the right, and how many such steps it takes at most (BrowserQuickWindowLayout).
constexpr int kQuickCascadeStep = 22;
constexpr int kQuickCascadeLimit = 8;

// A new window's identity, in the capitals the binding names windows in.
std::string NewWindowName() {
  return base::ToUpperASCII(base::Uuid::GenerateRandomV4().AsLowercaseString());
}

#if BUILDFLAG(IS_WIN)
// The smallest window in another app a Quick Window opens over, which leaves
// out palettes and the invisible windows some apps keep on screen.
constexpr int kMinimumForeignWindowSize = 160;

// Where another app's window `window` is on screen, in DIPs, while it is
// there and large enough to open a Quick Window over.
std::optional<gfx::Rect> ForeignWindowBounds(gfx::AcceleratedWidget window) {
  RECT rect;
  if (!window || !::IsWindow(window) || !::IsWindowVisible(window) || ::IsIconic(window) ||
      !::GetWindowRect(window, &rect)) {
    return std::nullopt;
  }
  const gfx::Rect bounds = display::win::GetScreenWin()->ScreenToDIPRect(window, gfx::Rect(rect));
  if (bounds.width() < kMinimumForeignWindowSize || bounds.height() < kMinimumForeignWindowSize) return std::nullopt;
  return bounds;
}

// The window in front, when it is another app's that a Quick Window can open
// over, rather than one of Ohm's own.
gfx::AcceleratedWidget ForeignForegroundWindow() {
  HWND window = ::GetForegroundWindow();
  DWORD process = 0;
  if (!window || !::GetWindowThreadProcessId(window, &process) || process == ::GetCurrentProcessId()) {
    return gfx::kNullAcceleratedWidget;
  }
  return ForeignWindowBounds(window) ? window : gfx::kNullAcceleratedWidget;
}
#endif

base::FilePath BesideExecutable(const base::FilePath::StringType& name) {
  return base::PathService::CheckedGet(base::DIR_EXE).Append(name);
}

base::FilePath SwitchOr(const char* name, const base::FilePath& fallback) {
  const auto* command_line = base::CommandLine::ForCurrentProcess();
  return command_line->HasSwitch(name) ? command_line->GetSwitchValuePath(name) : fallback;
}

// The desktop interface may attach its bridge after the page has loaded or
// from a succession of windows. Keep the registration with the WebContents.
class DesktopPageContent final
    : public content::WebContentsObserver,
      public content::WebContentsUserData<DesktopPageContent> {
 public:
  bool Add(const engine::AddContentScript& request) {
    if (request.source.empty()) return false;
    if (request.world == engine::PageScriptWorld::kPage) {
      if (!registered_page_scripts_.emplace(request.source, request.main_frame_only).second) return true;
      page_scripts_.emplace_back(request.source, request.main_frame_only);
      InstallInLoadedFrames();
      return true;
    }
    if (!registered_scripts_.emplace(request.source, request.main_frame_only).second) return true;
    scripts_.emplace_back(
        "(() => {\n"
        "  const installed = (globalThis.__ohmDesktopScripts ??= new Set());\n"
        "  const id = " + base::NumberToString(registered_scripts_.size()) + ";\n"
        "  if (installed.has(id)) return;\n"
        "  installed.add(id);\n"
        "  try {\n" + request.source + "\n  } catch (_) {}\n})();\n",
        request.main_frame_only);
    // PageContent starts and polls the shared bridge once per document. The
    // desktop installs its sources separately because registration can be late.
    if (scripts_.size() == 1) content_.Add({}, /*main_frame_only=*/false);
    InstallInLoadedFrames();
    return true;
  }

 private:
  friend class content::WebContentsUserData<DesktopPageContent>;
  WEB_CONTENTS_USER_DATA_KEY_DECL();

  DesktopPageContent(content::WebContents* contents,
                     const engine::Guid& page,
                     PageContent::Present present)
      : content::WebContentsObserver(contents),
        content::WebContentsUserData<DesktopPageContent>(*contents),
        content_(contents, page, std::move(present)) {}

  void InstallInDocument(content::RenderFrameHost* frame) {
    if ((scripts_.empty() && page_scripts_.empty()) || !frame || !frame->IsActive() ||
        !frame->IsRenderFrameLive() || frame->GetMainFrame() != web_contents()->GetPrimaryMainFrame()) {
      return;
    }
    if (!scripts_.empty()) content_.DocumentAvailable(frame);
    if (!scripts_.empty()) {
      std::string script = "(() => { if (!globalThis.__ohmBridge) return;\n";
      for (const auto& [source, main_frame_only] : scripts_) {
        if (!main_frame_only || frame->IsInPrimaryMainFrame()) script += source;
      }
      script += "})();";
      frame->ExecuteJavaScriptInIsolatedWorld(base::UTF8ToUTF16(script), base::NullCallback(), kContentWorldID);
    }
    if (!page_scripts_.empty()) {
      std::string script;
      for (const auto& [source, main_frame_only] : page_scripts_) {
        if (!main_frame_only || frame->IsInPrimaryMainFrame()) script += source + "\n";
      }
      if (!script.empty()) {
        frame->ExecuteJavaScriptInIsolatedWorld(base::UTF8ToUTF16(script), base::NullCallback(), 0);
      }
    }
  }

  void InstallInLoadedFrames() {
    auto* main = web_contents()->GetPrimaryMainFrame();
    main->ForEachRenderFrameHost([this](content::RenderFrameHost* frame) {
      if (frame->IsDOMContentLoaded()) InstallInDocument(frame);
    });
  }

  void PrimaryPageChanged(content::Page&) override { InstallInLoadedFrames(); }

  void PrimaryMainDocumentElementAvailable() override {
    InstallInDocument(web_contents()->GetPrimaryMainFrame());
  }

  void DOMContentLoaded(content::RenderFrameHost* frame) override { InstallInDocument(frame); }

  PageContent content_;
  std::set<std::pair<std::string, bool>> registered_scripts_;
  std::vector<std::pair<std::string, bool>> scripts_;
  std::set<std::pair<std::string, bool>> registered_page_scripts_;
  std::vector<std::pair<std::string, bool>> page_scripts_;
};

WEB_CONTENTS_USER_DATA_KEY_IMPL(DesktopPageContent);

// An embedded page can pause its muted players as its surface hides, before
// the interface's departure request arrives. Keep the players that were
// running at that transition. The renderer still decides if they may float.
class DesktopPictureInPicture final
    : public content::WebContentsObserver,
      public content::WebContentsUserData<DesktopPictureInPicture> {
 public:
  bool Enter(EnginePage& page, const engine::EnterPictureInPicture& request) {
    auto* player = PictureInPictureWindowManager::GetInstance();
    const auto now = base::TimeTicks::Now();
    if (player->IsInPictureInPicture() || now < reserved_until_) {
      return false;
    }
    reserved_until_ = now + base::Seconds(2);
    if (page.Answer(request) || (request.includes_muted && FloatFromHiddenPage(now))) {
      return true;
    }
    reserved_until_ = {};
    return false;
  }

 private:
  friend class content::WebContentsUserData<DesktopPictureInPicture>;
  WEB_CONTENTS_USER_DATA_KEY_DECL();

  explicit DesktopPictureInPicture(content::WebContents* contents)
      : content::WebContentsObserver(contents),
        content::WebContentsUserData<DesktopPictureInPicture>(*contents) {}

  bool FloatFromHiddenPage(base::TimeTicks now) {
    if (now - hidden_at_ >= base::Seconds(1)) {
      return false;
    }
    for (const auto& player : base::Reversed(players_at_hide_)) {
      if (content::VideoPictureInPictureWindowController::RequestPlayerPictureInPicture(
              web_contents(), player)) {
        return true;
      }
    }
    return false;
  }

  void MediaStartedPlaying(const MediaPlayerInfo& info, const content::MediaPlayerId& player) override {
    if (info.has_video) playing_.push_back(player);
  }

  void MediaStoppedPlaying(const MediaPlayerInfo& info, const content::MediaPlayerId& player,
                           MediaStoppedReason reason) override {
    std::erase(playing_, player);
  }

  void MediaDestroyed(const content::MediaPlayerId& player) override {
    std::erase(playing_, player);
    std::erase(players_at_hide_, player);
  }

  void PrimaryPageChanged(content::Page&) override {
    playing_.clear();
    players_at_hide_.clear();
  }

  void OnVisibilityWillChange(content::Visibility visibility) override {
    if (visibility == content::Visibility::VISIBLE) {
      players_at_hide_.clear();
    } else if (web_contents()->GetVisibility() == content::Visibility::VISIBLE) {
      players_at_hide_ = playing_;
      hidden_at_ = base::TimeTicks::Now();
    }
  }

  void MediaPictureInPictureChanged(bool active) override {
    if (active) reserved_until_ = {};
  }

  inline static base::TimeTicks reserved_until_;
  base::TimeTicks hidden_at_;
  std::vector<content::MediaPlayerId> playing_;
  std::vector<content::MediaPlayerId> players_at_hide_;
};

WEB_CONTENTS_USER_DATA_KEY_IMPL(DesktopPictureInPicture);

// Keeps the trusted click's link bounds in the document that received it.
class DesktopPeekSource final : public content::WebContentsObserver,
                                public content::WebContentsUserData<DesktopPeekSource> {
 public:
  using Reply = base::OnceCallback<void(std::optional<gfx::RectF>)>;

  void Read(const std::string& url, Reply reply) {
    auto* main = web_contents()->GetPrimaryMainFrame();
    auto* frame = web_contents()->GetFocusedFrame();
    if (!frame || frame->GetMainFrame() != main) frame = main;
    if (!frame->IsRenderFrameLive()) {
      std::move(reply).Run(std::nullopt);
      return;
    }
    const auto pending = std::make_shared<Reply>(std::move(reply));
    frame->ExecuteJavaScriptInIsolatedWorld(
        u"globalThis.__ohmTakePeekBounds?.()",
        base::BindOnce(&DesktopPeekSource::Answer, frame->GetGlobalId(), GURL(url), pending), kContentWorldID);
    // An unresponsive page can still open its already staged link.
    base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
        FROM_HERE,
        base::BindOnce([](std::shared_ptr<Reply> reply) {
          if (*reply) std::move(*reply).Run(std::nullopt);
        }, pending),
        base::Milliseconds(120));
  }

 private:
  friend class content::WebContentsUserData<DesktopPeekSource>;
  WEB_CONTENTS_USER_DATA_KEY_DECL();

  static constexpr char16_t kCapture[] = uR"JS(
    (() => {
      if (globalThis.__ohmTakePeekBounds) return;
      let last;
      globalThis.__ohmTakePeekBounds = () => {
        const click = last;
        last = undefined;
        return click && performance.now() - click.time <= 1000 ? click : null;
      };
      addEventListener("click", (event) => {
        if (!event.isTrusted) return;
        last = undefined;
        const link = event.composedPath().find((part) => part instanceof Element && part.matches("a[href]"));
        if (!link) return;
        const rect = link.getBoundingClientRect();
        let { x, y } = rect;
        let frame = window;
        while (frame !== frame.top) {
          const element = frame.frameElement;
          if (!element) break;
          const bounds = element.getBoundingClientRect();
          x += bounds.x + element.clientLeft;
          y += bounds.y + element.clientTop;
          frame = frame.parent;
        }
        const viewport = frame.visualViewport;
        const scale = viewport?.scale ?? 1;
        last = {
          url: new URL(link.getAttribute("href"), link.baseURI).href,
          time: performance.now(),
          rect: {
            x: (x - (viewport?.offsetLeft ?? 0)) * scale,
            y: (y - (viewport?.offsetTop ?? 0)) * scale,
            width: rect.width * scale,
            height: rect.height * scale,
            local: frame !== frame.top,
          },
        };
      }, { capture: true, passive: true });
    })();
  )JS";

  explicit DesktopPeekSource(content::WebContents* contents)
      : content::WebContentsObserver(contents), content::WebContentsUserData<DesktopPeekSource>(*contents) {
    contents->GetPrimaryMainFrame()->ForEachRenderFrameHost(
        [](content::RenderFrameHost* frame) { Listen(frame); });
  }

  static void Listen(content::RenderFrameHost* frame) {
    if (frame->IsActive() && frame->IsRenderFrameLive()) {
      frame->ExecuteJavaScriptInIsolatedWorld(kCapture, base::NullCallback(), kContentWorldID);
    }
  }

  void PrimaryMainDocumentElementAvailable() override { Listen(web_contents()->GetPrimaryMainFrame()); }
  void DOMContentLoaded(content::RenderFrameHost* frame) override { Listen(frame); }

  static std::optional<gfx::RectF> InPage(content::RenderFrameHost* frame, const base::DictValue* rect) {
    if (!rect || !frame || !frame->IsActive()) return std::nullopt;
    const auto x = rect->FindDouble("x");
    const auto y = rect->FindDouble("y");
    const auto width = rect->FindDouble("width");
    const auto height = rect->FindDouble("height");
    if (!x || !y || !width || !height || !std::isfinite(*x) || !std::isfinite(*y) ||
        !std::isfinite(*width) || !std::isfinite(*height) || *width <= 0 || *height <= 0) {
      return std::nullopt;
    }
    auto* contents = content::WebContents::FromRenderFrameHost(frame);
    if (!contents) return std::nullopt;
    const double zoom = blink::ZoomLevelToZoomFactor(content::HostZoomMap::GetZoomLevel(contents));
    gfx::RectF bounds(*x * zoom, *y * zoom, *width * zoom, *height * zoom);
    if (rect->FindBool("local").value_or(false)) {
      auto* view = frame->GetView();
      if (!view || view == contents->GetPrimaryMainFrame()->GetView()) return std::nullopt;
      const auto top = view->TransformPointToRootCoordSpaceF(bounds.origin());
      const auto bottom = view->TransformPointToRootCoordSpaceF(bounds.bottom_right());
      bounds = gfx::BoundingRect(top, bottom);
    }
    return bounds;
  }

  static void Answer(content::GlobalRenderFrameHostId frame, const GURL& url,
                     std::shared_ptr<Reply> reply, base::Value value) {
    if (!*reply) return;
    const auto* click = value.GetIfDict();
    const auto* captured_href = click ? click->FindString("url") : nullptr;
    const GURL captured(captured_href ? *captured_href : std::string());
    if (!captured.is_valid() || !url.is_valid() || PlatformURL(captured) != PlatformURL(url)) {
      std::move(*reply).Run(std::nullopt);
      return;
    }
    std::move(*reply).Run(InPage(content::RenderFrameHost::FromID(frame), click->FindDict("rect")));
  }
};

WEB_CONTENTS_USER_DATA_KEY_IMPL(DesktopPeekSource);

// Connects the page's live engine zoom to the desktop interfaces that may
// show it. The observation stays with the WebContents when windows change.
class DesktopPageZoom final : public zoom::ZoomObserver,
                              public content::WebContentsUserData<DesktopPageZoom> {
 public:
  using Report = base::RepeatingCallback<void(double)>;

  ~DesktopPageZoom() override {
    if (controller_) controller_->RemoveObserver(this);
  }

  double Factor() const { return blink::ZoomLevelToZoomFactor(controller_->GetZoomLevel()); }

 private:
  friend class content::WebContentsUserData<DesktopPageZoom>;
  WEB_CONTENTS_USER_DATA_KEY_DECL();

  DesktopPageZoom(content::WebContents* contents, zoom::ZoomController* controller, Report report)
      : content::WebContentsUserData<DesktopPageZoom>(*contents),
        controller_(controller),
        report_(std::move(report)),
        reported_level_(controller->GetZoomLevel()) {
    controller_->AddObserver(this);
  }

  void OnZoomControllerDestroyed(zoom::ZoomController* controller) override {
    controller->RemoveObserver(this);
    controller_ = nullptr;
  }

  void OnZoomChanged(const zoom::ZoomController::ZoomChangedEventData& data) override {
    if (blink::ZoomValuesEqual(reported_level_, data.new_zoom_level)) return;
    reported_level_ = data.new_zoom_level;
    report_.Run(blink::ZoomLevelToZoomFactor(reported_level_));
  }

  raw_ptr<zoom::ZoomController> controller_;
  const Report report_;
  double reported_level_;
};

WEB_CONTENTS_USER_DATA_KEY_IMPL(DesktopPageZoom);

}  // namespace

// Ties a credential report to recent browser-delivered input on the focused
// main widget of the page shown in an active Ohm window.
class DesktopLoginPage final : public content::WebContentsObserver,
                               public content::RenderWidgetHost::InputEventObserver,
                               public content::RenderWidgetHostObserver {
 public:
  using CanUsePage = base::RepeatingCallback<bool()>;

  DesktopLoginPage(content::WebContents* contents, CanUsePage can_use_page)
      : content::WebContentsObserver(contents),
        can_use_page_(std::move(can_use_page)) {
    Follow(contents->GetPrimaryMainFrame());
  }
  ~DesktopLoginPage() override { Follow(nullptr); }

  bool HasInput() const { return FreshLoginInput(input_); }
  bool TakeKeyboardChoice() {
    return FreshLoginInput(std::exchange(keyboard_choice_, base::TimeTicks()));
  }

  void PrimaryPageChanged(content::Page&) override { ResetInput(); }

  void RenderFrameHostChanged(content::RenderFrameHost* old_host,
                              content::RenderFrameHost* new_host) override {
    if (new_host && new_host->IsInPrimaryMainFrame()) {
      Follow(new_host);
    }
  }

  void RenderWidgetHostDestroyed(content::RenderWidgetHost* host) override {
    Follow(nullptr);
  }

  void OnInputEvent(const content::RenderWidgetHost& host,
                    const blink::WebInputEvent& event,
                    InputEventSource source) override {
    auto* view = widget_->GetView();
    if (IsLoginActivation(event, source, /*choosing=*/false) &&
        view && view->HasFocus() && can_use_page_.Run()) {
      input_ = base::TimeTicks::Now();
      if (event.GetType() == blink::WebInputEvent::Type::kRawKeyDown &&
          static_cast<const blink::WebKeyboardEvent&>(event).windows_key_code ==
              ui::VKEY_RETURN) {
        keyboard_choice_ = input_;
      }
    }
  }

 private:
  void ResetInput() {
    input_ = base::TimeTicks();
    keyboard_choice_ = base::TimeTicks();
  }

  void Follow(content::RenderFrameHost* frame) {
    if (widget_) {
      widget_->RemoveInputEventObserver(this);
      widget_->RemoveObserver(this);
    }
    ResetInput();
    widget_ = frame ? frame->GetRenderWidgetHost() : nullptr;
    if (widget_) {
      widget_->AddInputEventObserver(this);
      widget_->AddObserver(this);
    }
  }

  const CanUsePage can_use_page_;
  raw_ptr<content::RenderWidgetHost> widget_ = nullptr;
  base::TimeTicks input_;
  base::TimeTicks keyboard_choice_;
};

const char* WindowKindName(WindowKind kind) {
  switch (kind) {
    case WindowKind::kBrowser:
      return "browser";
    case WindowKind::kPrivate:
      return "private";
    case WindowKind::kQuick:
      return "quick";
    case WindowKind::kBlank:
      return "blank";
  }
}

const char* CloseReasonName(CloseReason reason) {
  switch (reason) {
    case CloseReason::kWindow:
      return "window";
    case CloseReason::kQuit:
      return "quit";
    case CloseReason::kUpdate:
      return "update";
  }
}

// The extension document lives with its opening page, while the window
// embeds its surface in whichever card row the interface is showing.
class DesktopHost::SidePanel final : public extensions::ExtensionView,
                                     public extensions::ExtensionHostObserver,
                                     public extensions::SidePanelService::Observer,
                                     public content::WebContentsObserver {
 public:
  static GURL ResolveURL(extensions::SidePanelService& service,
                         const extensions::Extension& extension,
                         content::WebContents& opener) {
    const auto options = service.GetOptions(extension, sessions::SessionTabHelper::IdForTab(&opener).id());
    if (!options.path || options.path->empty() || options.enabled == false) return {};
    return extension.ResolveExtensionURL(*options.path);
  }

  SidePanel(content::WebContents* opener,
            extensions::SidePanelService& service,
            std::unique_ptr<extensions::ExtensionViewHost> host,
            std::string extension,
            std::string title,
            base::RepeatingClosure dismissed)
      : content::WebContentsObserver(opener),
        host_(std::move(host)),
        extension_(std::move(extension)),
        title_(std::move(title)),
        dismissed_(std::move(dismissed)),
        content_id_(surface_embed::SurfaceEmbedHandle::CreateForWebContents(host_->host_contents())
                        ->id().ToString()) {
    host_->set_view(this);
    host_->AddObserver(this);
    host_->SetCloseHandler(base::BindOnce(
        [](base::WeakPtr<SidePanel> panel, extensions::ExtensionHost*) {
          if (panel) panel->PostDismissal();
        }, weak_factory_.GetWeakPtr()));
    observation_.Observe(&service);
    host_->CreateRendererSoon();
  }

  ~SidePanel() override {
    if (host_) host_->RemoveObserver(this);
  }

  const std::string& extension() const { return extension_; }
  bool is_dismissing() const { return dismissing_; }
  bool Shows(const GURL& url) const {
    return !dismissing_ && host_ && host_->initial_url() == url;
  }

  base::Value Describe(const std::string& page) const {
    return base::Value(base::DictValue()
                           .Set("pageId", base::ToLowerASCII(page))
                           .Set("extensionId", extension_)
                           .Set("title", title_)
                           .Set("contentId", content_id_));
  }

  gfx::NativeView GetNativeView() override {
    return host_ ? host_->host_contents()->GetNativeView() : gfx::NativeView();
  }
  void ResizeDueToAutoResize(content::WebContents*, const gfx::Size&) override {}
  void RenderFrameCreated(content::RenderFrameHost*) override {}
  bool HandleKeyboardEvent(content::WebContents* source,
                           const input::NativeWebKeyboardEvent& event) override {
    auto& desktop = DesktopHost::Get();
    auto* bridge = desktop.BridgeShowing(web_contents());
    return bridge && desktop.OfferKey(
        desktop.FrameFor(bridge->Window()), event, KeyStage::kLetGo, source);
  }
  void OnLoaded() override {}

  void OnExtensionHostDestroyed(extensions::ExtensionHost* host) override {
    DCHECK_EQ(host_.get(), host);
    host_.release();
    PostDismissal();
  }

  void OnPanelOptionsChanged(const extensions::ExtensionId& extension,
                             const extensions::api::side_panel::PanelOptions&) override {
    if (extension != extension_ || !host_ || !host_->extension() || !web_contents()) return;
    // A default-path change may leave this tab's override intact.
    if (!Shows(ResolveURL(*observation_.GetSource(), *host_->extension(), *web_contents()))) {
      PostDismissal();
    }
  }

  void OnSidePanelServiceShutdown() override {
    observation_.Reset();
    PostDismissal();
  }

  void WebContentsDestroyed() override {
    // The panel host's tab delegate must go before the opening contents.
    auto dismissed = dismissed_;
    dismissed.Run();
  }

 private:
  void PostDismissal() {
    // A document can close itself inside its own delegate. Wait until that
    // call unwinds, and cancel if this document is already replaced.
    if (dismissing_) return;
    dismissing_ = true;
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(
            [](base::WeakPtr<SidePanel> panel) {
              if (!panel) return;
              auto dismissed = panel->dismissed_;
              dismissed.Run();
            },
            weak_factory_.GetWeakPtr()));
  }

  std::unique_ptr<extensions::ExtensionViewHost> host_;
  const std::string extension_;
  const std::string title_;
  base::RepeatingClosure dismissed_;
  const std::string content_id_;
  bool dismissing_ = false;
  base::ScopedObservation<extensions::SidePanelService, extensions::SidePanelService::Observer>
      observation_{this};
  base::WeakPtrFactory<SidePanel> weak_factory_{this};
};

// One device check, shared by all windows. Only the core chooses addresses
// and only the native updater can return response bodies.
class DesktopHost::FilterUpdater {
 public:
  explicit FilterUpdater(DesktopHost& host) : host_(host) {}

  void Check(base::OnceCallback<void(ohm_status_t)> finished) {
    waiters_.push_back(std::move(finished));
    if (waiters_.size() > 1) return;
    const CoreReply reply = host_->core_->DueFilterDownloads(host_->app_);
    if (reply.status != OHM_OK) {
      Finish(reply.status);
      return;
    }
    engine::WireReader reader(reply.bytes.data(), reply.bytes.size());
    std::vector<Download> due;
    if (!engine::Read(reader, due) || !reader.AtEnd()) {
      Finish(OHM_INVALID_MESSAGE);
      return;
    }
    // The core gives catalog lists first. Keep that order when taking from the back.
    std::ranges::reverse(due);
    due_ = std::move(due);
    Advance();
  }

 private:
  struct Download {
    engine::Guid id;
    std::string address;
    std::string entity_tag;
    std::string last_modified;

    friend bool Read(engine::WireReader& reader, Download& value) {
      return engine::Read(reader, value.id) && engine::Read(reader, value.address) &&
             engine::Read(reader, value.entity_tag) && engine::Read(reader, value.last_modified);
    }
  };

  enum class Outcome { kFailed, kFetched, kNotModified, kTooLarge };

  static bool Allowed(const GURL& url) {
    return url.is_valid() && url.SchemeIs(url::kHttpsScheme) && !url.has_username() && !url.has_password();
  }

  void Advance() {
    while (!due_.empty()) {
      const Download& download = due_.back();
      const GURL url(download.address);
      if (!Allowed(url)) {
        Report(Outcome::kFailed);
        continue;
      }
      auto request = std::make_unique<network::ResourceRequest>();
      request->url = url;
      request->credentials_mode = network::mojom::CredentialsMode::kOmit;
      request->load_flags = net::LOAD_DISABLE_CACHE;
      if (!download.entity_tag.empty() && net::HttpUtil::IsValidHeaderValue(download.entity_tag))
        request->headers.SetHeader(net::HttpRequestHeaders::kIfNoneMatch, download.entity_tag);
      if (!download.last_modified.empty() && net::HttpUtil::IsValidHeaderValue(download.last_modified))
        request->headers.SetHeader(net::HttpRequestHeaders::kIfModifiedSince, download.last_modified);
      loader_ = network::SimpleURLLoader::Create(std::move(request), kFilterListAnnotation);
      loader_->SetTimeoutDuration(base::Minutes(1));
      // Deleting the loader cancels these callbacks, including at shutdown.
      loader_->SetOnRedirectCallback(base::BindRepeating(&FilterUpdater::Redirected, base::Unretained(this)));
      loader_->DownloadToTempFile(g_browser_process->shared_url_loader_factory().get(),
                                  base::BindOnce(&FilterUpdater::Downloaded, base::Unretained(this)),
                                  kMaximumFilterDownloadBytes);
      return;
    }
    Finish(status_);
  }

  void Redirected(const GURL& previous, const net::RedirectInfo& redirect,
                  const network::mojom::URLResponseHead&, std::vector<std::string>* removed_headers) {
    if (Allowed(redirect.new_url)) {
      if (!previous.EqualsIgnoringRef(redirect.new_url)) {
        removed_headers->push_back(net::HttpRequestHeaders::kIfNoneMatch);
        removed_headers->push_back(net::HttpRequestHeaders::kIfModifiedSince);
      }
      return;
    }
    loader_.reset();
    Report(Outcome::kFailed);
    Advance();
  }

  void Downloaded(base::FilePath file) {
    if (file.empty()) {
      Read(std::nullopt);
      return;
    }
    base::ThreadPool::PostTaskAndReplyWithResult(
        FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE, base::TaskShutdownBehavior::BLOCK_SHUTDOWN},
        base::BindOnce([](base::FilePath file) -> std::optional<std::string> {
          std::string text;
          const bool read = base::ReadFileToString(file, &text);
          base::DeleteFile(file);
          if (!read) return std::nullopt;
          return text;
        }, std::move(file)),
        base::BindOnce(&FilterUpdater::Read, weak_factory_.GetWeakPtr()));
  }

  void Read(std::optional<std::string> text) {
    const auto* head = loader_->ResponseInfo();
    const net::HttpResponseHeaders* headers = head ? head->headers.get() : nullptr;
    if (headers && headers->response_code() == net::HTTP_NOT_MODIFIED) {
      Report(Outcome::kNotModified);
    } else if (loader_->NetError() == net::ERR_INSUFFICIENT_RESOURCES) {
      Report(Outcome::kTooLarge);
    } else if (text && headers && headers->response_code() == net::HTTP_OK &&
               base::IsStringUTF8AllowingNoncharacters(*text)) {
      // The core stores these validators under the subscription's address.
      const bool original_address = loader_->GetFinalURL().EqualsIgnoringRef(GURL(due_.back().address));
      Report(Outcome::kFetched, *text,
             original_address ? headers->GetNormalizedHeader("ETag").value_or("") : "",
             original_address ? headers->GetNormalizedHeader("Last-Modified").value_or("") : "");
    } else {
      Report(Outcome::kFailed);
    }
    loader_.reset();
    Advance();
  }

  void Report(Outcome outcome, const std::string& text = {},
              const std::string& entity_tag = {}, const std::string& last_modified = {}) {
    const Download& download = due_.back();
    engine::WireWriter writer;
    engine::Write(writer, download.id);
    engine::Write(writer, download.address);
    writer.WriteVarint(static_cast<uint32_t>(outcome));
    engine::Write(writer, text);
    engine::Write(writer, entity_tag);
    engine::Write(writer, last_modified);
    due_.pop_back();
    const auto reply = host_->core_->FinishFilterDownload(host_->app_, writer.Take());
    if (reply.status == OHM_OK) host_->Publish(reply, nullptr);
    else status_ = reply.status;
  }

  void Finish(ohm_status_t status) {
    status_ = OHM_OK;
    for (auto& finished : std::exchange(waiters_, {})) std::move(finished).Run(status);
  }

  const raw_ref<DesktopHost> host_;
  std::vector<Download> due_;
  std::vector<base::OnceCallback<void(ohm_status_t)>> waiters_;
  std::unique_ptr<network::SimpleURLLoader> loader_;
  ohm_status_t status_ = OHM_OK;
  base::WeakPtrFactory<FilterUpdater> weak_factory_{this};
};

// The core supplies this once, before the first pages open. Every Space
// uses the same device preference and the private window inherits it from
// its original profile. Dictionaries follow the system's language list.
class DesktopHost::PageSpelling final : public ProfileManagerObserver {
 public:
  explicit PageSpelling(bool enabled) : enabled_(enabled) {
#if BUILDFLAG(IS_WIN)
    for (const auto& tag : base::i18n::GetUserPreferredUILanguageList()) {
      std::string language =
          SpellcheckService::GetSupportedAcceptLanguageCode(std::string(tag.tag_string()));
      if (!language.empty() && !dictionaries_.contains(language)) {
        dictionaries_.Append(std::move(language));
      }
    }
#endif
    auto* manager = g_browser_process->profile_manager();
    observation_.Observe(manager);
    for (Profile* profile : manager->GetLoadedProfiles()) {
      OnProfileAdded(profile);
    }
  }

  void OnProfileAdded(Profile* profile) override {
    if (!profile->IsRegularProfile()) return;
    PrefService* prefs = profile->GetPrefs();
    prefs->SetBoolean(spellcheck::prefs::kSpellCheckUseSpellingService, false);
#if BUILDFLAG(IS_WIN)
    if (!dictionaries_.empty()) {
      prefs->SetList(spellcheck::prefs::kSpellCheckDictionaries, dictionaries_.Clone());
    }
#endif
    prefs->SetBoolean(spellcheck::prefs::kSpellCheckEnable, enabled_);
  }

  void OnProfileManagerDestroying() override { observation_.Reset(); }

 private:
  const bool enabled_;
#if BUILDFLAG(IS_WIN)
  base::ListValue dictionaries_;
#endif
  base::ScopedObservation<ProfileManager, ProfileManagerObserver> observation_{this};
};

// static
DesktopHost& DesktopHost::Get() {
  static base::NoDestructor<DesktopHost> host;
  return *host;
}

DesktopHost::DesktopHost() = default;
DesktopHost::~DesktopHost() = default;

void DesktopHost::Start(Browser* bootstrap) {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  if (started_) return;
  started_ = true;
  interface_profile_ = bootstrap->GetProfile();
  // The interface's files are served only from inside this folder, which a
  // relative switch would leave ambiguous.
  interface_directory_ =
      base::MakeAbsoluteFilePath(SwitchOr(kInterfaceSwitch, BesideExecutable(FILE_PATH_LITERAL("interface"))));
  core_ = CoreLibrary::Load(SwitchOr(kCoreSwitch, BesideExecutable(FILE_PATH_LITERAL("OhmKernel.Native.dll"))));
  CHECK(core_) << "Ohm cannot run without its native core";
  content::WebUIConfigMap::GetInstance().AddWebUIConfig(std::make_unique<OhmDesktopUIConfig>());
  auto& binding = EngineBinding::Get();
  binding.SetShell(this);
  content::SetOhmLinkPull(+[](content::WebContents* contents, const content::DropData& data,
                                const gfx::Point& location) {
    // Preserve native drags with file, image, selection or custom data.
    if (!contents || data.url_infos.size() != 1 || !data.url_infos[0].url.SchemeIsHTTPOrHTTPS() ||
        data.url_infos[0].url.spec().size() > 8192 || data.download_metadata ||
        !data.filenames.empty() || !data.file_system_files.empty() ||
        !data.file_contents.empty() || data.file_contents_source_url.is_valid() ||
        std::ranges::any_of(data.custom_data, [](const auto& entry) {
          return entry.first != u"chromium/x-drag-id";
        }) || !data.text || *data.text != base::UTF8ToUTF16(data.url_infos[0].url.spec())) {
      return false;
    }
    auto* focused = contents->GetFocusedFrame();
    if (!focused || !focused->GetView() || !focused->GetView()->GetSelectedText().empty())
      return false;
    auto* frame = DesktopHost::Get().FrameShowing(contents);
    auto* page = EngineBinding::Get().PageFor(contents);
    return frame && page && frame->BeginLinkPull(*page, data.url_infos[0].url, location);
  });
  ohm_engine_pages_t pages = binding.Pages();
  pages.present_to(pages.context, &DesktopHost::Present, this);
#if BUILDFLAG(IS_WIN)
  const auto* command = base::CommandLine::ForCurrentProcess();
  const auto profile = command->GetSwitchValuePath(switches::kUserDataDir);
  if (!IsInstalledProduct() && command->HasSwitch(kLoginSwitch) &&
      command->HasSwitch(kCoreSwitch) && command->HasSwitch(kInterfaceSwitch) &&
      !command->HasSwitch("remote-allow-origins") &&
      !command->HasSwitch("remote-debugging-pipe") && profile.IsAbsolute() &&
      base::Environment::Create()->GetVar("OHM_ISOLATED_SESSION") == "1") {
    login_test_root_ = profile;
    login_source_ = core_->BridgeSource("credentials");
  }
#endif
  // Windows ending the session asks no one, as on the Mac, and ends the
  // process soon after; the core saves what it accepted first.
  closing_all_browsers_ = chrome::AddClosingAllBrowsersCallback(base::BindRepeating([](bool closing) {
    if (closing && browser_shutdown::GetShutdownType() == browser_shutdown::ShutdownType::kEndSession) {
      DesktopHost::Get().CloseCore();
    }
  }));
  // The launch after an update clears up after its Setup.
  DesktopUpdates::Get().LastInstall(base::DoNothing());
  if (std::exchange(launches_private_, false)) {
    OpenPrivateWindow(std::nullopt);
    return;
  }
  if (!launch_opens_.empty() || pending_quick_window_) {
    DeferBrowserForLaunch();
    return;
  }
  OpenWindow(std::nullopt, /*activates=*/true, /*launches=*/true);
}

DesktopFrame* DesktopHost::OpenWindow(std::optional<std::string> window, bool activates, bool launches) {
  // A private jump task can start the process without opening regular
  // sessions. The first regular window still runs their normal launch.
  const bool first = !std::exchange(has_opened_regular_window_, true);
  launches |= first && !window;
  std::string name = window ? base::ToUpperASCII(*window) : NewWindowName();
  return AddFrame(
      std::make_unique<DesktopFrame>(std::move(name), interface_profile_.get(), WindowKind::kBrowser, launches),
      activates);
}

DesktopFrame* DesktopHost::OpenBlankWindow(std::string space,
                                          std::string profile) {
  auto frame = std::make_unique<DesktopFrame>(
      NewWindowName(), interface_profile_.get(), WindowKind::kBlank,
      /*launches=*/false);
  frame->SetBorrowedSpace(std::move(space), std::move(profile));
  return AddFrame(std::move(frame), /*activates=*/true);
}

// A captured sidebar pointer stays relative to its interface on release.
std::optional<DesktopFrame*> DesktopHost::LocateTabDrop(DesktopFrame& source,
                                                        gfx::Point point) const {
  const auto origin = source.web_view()->GetBoundsInScreen().origin();
  point.Offset(origin.x(), origin.y());
  if (source.widget()->GetWindowBoundsInScreen().Contains(point)) return std::nullopt;
  const auto hit = display::Screen::Get()->GetWindowAtScreenPoint(point);
  if (!hit) return nullptr;
  auto* widget = views::Widget::GetTopLevelWidgetForNativeView(hit);
  for (const auto& frame : frames_) {
    if (frame->widget() == widget && frame.get() != &source && !frame->finishing() &&
        frame->kind() != WindowKind::kQuick && !frame->widget()->IsMinimized()) {
      return frame.get();
    }
  }
  return std::nullopt;
}

DesktopFrame* DesktopHost::OpenTabDropWindow(DesktopFrame& source, std::string space,
                                             std::string profile, gfx::Point point,
                                             gfx::Point anchor) {
  auto location = LocateTabDrop(source, point);
  if (!location || *location || source.kind() == WindowKind::kPrivate ||
      source.kind() == WindowKind::kQuick) {
    return nullptr;
  }
  const auto origin = source.web_view()->GetBoundsInScreen().origin();
  point.Offset(origin.x(), origin.y());
  const gfx::Rect work_area =
      display::Screen::Get()->GetDisplayNearestPoint(point).work_area();
  gfx::Rect bounds(point - gfx::Vector2d(anchor.x(), anchor.y()),
                   DesktopFrame::SizeFor(WindowKind::kBlank));
  bounds.AdjustToFit(work_area);
  auto frame = std::make_unique<DesktopFrame>(
      NewWindowName(), interface_profile_.get(), WindowKind::kBlank,
      /*launches=*/false, bounds);
  frame->SetBorrowedSpace(std::move(space), std::move(profile));
  frame->set_tab_drop_source(source.window());
  return AddFrame(std::move(frame), /*activates=*/false);
}

DesktopFrame* DesktopHost::OpenPrivateWindow(std::optional<std::string> url) {
  std::vector<std::string> opens;
  if (url && GURL(*url).is_valid()) opens.push_back(*url);
  DesktopFrame* frame = PrivateFrame();
  if (!frame) {
    auto opening = std::make_unique<DesktopFrame>(NewWindowName(), interface_profile_.get(), WindowKind::kPrivate,
                                                  /*launches=*/false);
    opening->AddOpens(std::move(opens));
    return AddFrame(std::move(opening), /*activates=*/true);
  }
  BringForward(frame);
  if (opens.empty()) return frame;
  // Keep addresses through startup recovery until the session takes them.
  DesktopBridge* bridge = BridgeFor(frame);
  if (bridge && bridge->IsJavascriptAllowed() && bridge->receives_addresses()) {
    base::ListValue urls;
    for (std::string& open : opens) urls.Append(std::move(open));
    bridge->OpenAddresses(std::move(urls));
  } else {
    frame->AddOpens(std::move(opens));
  }
  return frame;
}

DesktopFrame* DesktopHost::OpenQuickWindow(std::string request, DesktopFrame* requester, bool from_app) {
  // A link from another app opens over the window the person was in there,
  // which the launch kept; that window is used once.
  if (requester && requester->defers_browser()) requester = nullptr;
  const gfx::AcceleratedWidget source = from_app ? std::exchange(launch_source_, gfx::kNullAcceleratedWidget)
                                                 : gfx::kNullAcceleratedWidget;
  auto opening =
      std::make_unique<DesktopFrame>(NewWindowName(), interface_profile_.get(), WindowKind::kQuick,
                                     /*launches=*/false, QuickWindowBounds(requester, source), std::move(request));
  opening->set_return_window(source);
  return AddFrame(std::move(opening), /*activates=*/true);
}

DesktopFrame* DesktopHost::AddFrame(std::unique_ptr<DesktopFrame> frame, bool activates) {
  frames_.push_back(std::move(frame));
  DesktopFrame* added = frames_.back().get();
  added->Show(activates);
  return added;
}

gfx::Rect DesktopHost::QuickWindowBounds(const DesktopFrame* requester, gfx::AcceleratedWidget source) const {
  std::optional<gfx::Rect> over;
#if BUILDFLAG(IS_WIN)
  over = ForeignWindowBounds(source);
#endif
  if (!over && requester && requester->widget()) over = requester->widget()->GetWindowBoundsInScreen();
  display::Screen* screen = display::Screen::Get();
  const gfx::Rect work_area = (over ? screen->GetDisplayMatching(*over) : screen->GetPrimaryDisplay()).work_area();
  gfx::Size size = DesktopFrame::SizeFor(WindowKind::kQuick);
  size.SetToMin(work_area.size());
  const gfx::Point centre = over ? over->CenterPoint() : work_area.CenterPoint();
  gfx::Rect bounds(centre - gfx::Vector2d(size.width() / 2, size.height() / 2), size);
  bounds.AdjustToFit(work_area);
  for (int step = 0; step < kQuickCascadeLimit; ++step) {
    const bool taken = std::ranges::any_of(frames_, [&bounds](const auto& open) {
      return open->kind() == WindowKind::kQuick && open->widget() &&
             open->widget()->GetWindowBoundsInScreen().origin() == bounds.origin();
    });
    if (!taken) break;
    bounds.Offset(kQuickCascadeStep, kQuickCascadeStep);
  }
  bounds.AdjustToFit(work_area);
  return bounds;
}

DesktopFrame* DesktopHost::FrameForContents(const content::WebContents* contents) const {
  for (const auto& frame : frames_) {
    if (frame->interface_contents() == contents) return frame.get();
  }
  return nullptr;
}

void DesktopHost::ShowLinkPull(DesktopFrame* frame, base::DictValue report) {
  if (auto* bridge = BridgeFor(frame); bridge && bridge->IsJavascriptAllowed())
    bridge->LinkPull(std::move(report));
}

DesktopFrame* DesktopHost::FrameShowing(content::WebContents* contents) const {
  if (!contents || !contents->GetSurfaceEmbedConnector()) return nullptr;
  DesktopBridge* bridge = BridgeShowing(contents);
  DesktopFrame* frame = bridge && bridge->IsJavascriptAllowed() ? FrameFor(bridge->Window()) : nullptr;
  return frame && !frame->finishing() ? frame : nullptr;
}

DesktopFrame* DesktopHost::FrameForPageFullscreen(const Browser* browser) const {
  for (const auto& frame : frames_) {
    if (frame->fullscreen_browser() == browser) return frame.get();
  }
  return nullptr;
}

DesktopFrame* DesktopHost::FrameFor(const std::string& window) const {
  for (const auto& frame : frames_) {
    if (base::EqualsCaseInsensitiveASCII(frame->window(), window)) return frame.get();
  }
  return nullptr;
}

DesktopFrame* DesktopHost::FrameInUse() const {
  DesktopFrame* latest = nullptr;
  for (const auto& frame : frames_) {
    if (!latest || frame->activation() > latest->activation()) latest = frame.get();
  }
  return latest;
}

DesktopFrame* DesktopHost::BrowsingFrameInUse() const {
  DesktopFrame* latest = nullptr;
  for (const auto& frame : frames_) {
    if (frame->kind() != WindowKind::kBrowser || frame->defers_browser() || frame->finishing()) continue;
    if (!latest || frame->activation() > latest->activation()) latest = frame.get();
  }
  return latest;
}

DesktopFrame* DesktopHost::PrivateFrame() const {
  for (const auto& frame : frames_) {
    if (frame->kind() == WindowKind::kPrivate) return frame.get();
  }
  return nullptr;
}

DesktopFrame* DesktopHost::FrameForBrowser(const Browser* browser) const {
  if (!started_) return nullptr;
  const auto& browsers = EngineBinding::Get().Browsers();
  DesktopFrame* frame = FrameFor(browsers.WindowOf(browser));
  if (!frame) frame = FrameFor(browsers.creating_window());
  if (!frame) frame = FrameInUse();
  return frame;
}

views::Widget* DesktopHost::WidgetForBrowser(const Browser* browser) const {
  DesktopFrame* frame = FrameForBrowser(browser);
  return frame ? frame->widget() : nullptr;
}

void DesktopHost::FrameClosed(DesktopFrame* frame) {
  // A renderer can disappear before it confirms close. Tell the core while
  // it can still release the frame's pages before their browser goes away.
  if (app_ && (frame->kind() == WindowKind::kPrivate || frame->kind() == WindowKind::kBlank)) {
    CoreReply reply = core_->FrameRemoved(app_, frame->window());
    if (reply.status == OHM_OK) {
      Publish(reply, BridgeFor(frame));
    } else {
      LOG(ERROR) << "The core could not discard a closed window: " << reply.status;
    }
  }
  const auto position = std::ranges::find_if(
      frames_, [frame](const auto& open) { return open.get() == frame; });
  CHECK(position != frames_.end());
  ClearLogin(frame->window(), BridgeFor(frame), LoginLifecycle::kDispose);
  // Destroying the widget also destroys its bridge, which can look up other
  // frames. Take ownership out before erasing and let it die after cleanup.
  auto closing = std::move(*position);
  frames_.erase(position);
  EngineBinding& binding = EngineBinding::Get();
  binding.Browsers().CloseWindow(frame->window());
  // Closing the private window ends private browsing: the engine lets go of
  // its off-the-record profiles, and only of those.
  for (const std::string& profile : frame->released_profiles()) {
    const std::string id = base::ToUpperASCII(profile);
    if (Profile* engine_profile = binding.Profiles().Find(id); engine_profile && engine_profile->IsOffTheRecord()) {
      binding.ReleaseProfile(id);
    }
  }
}

base::ListValue DesktopHost::WindowStack() const {
  std::vector<DesktopFrame*> stacked;
  for (const auto& open : frames_) {
    if (open->kind() == WindowKind::kBrowser && !open->defers_browser()) stacked.push_back(open.get());
  }
  std::ranges::sort(stacked, std::ranges::greater(), &DesktopFrame::activation);
  base::ListValue stack;
  for (DesktopFrame* open : stacked) stack.Append(open->window());
  return stack;
}

bool DesktopHost::RequestClose(DesktopFrame* frame) {
  DesktopBridge* bridge = BridgeFor(frame);
  if (!bridge || !bridge->IsJavascriptAllowed()) return false;
  base::ListValue stack = WindowStack();
  // The window's pages, which the interface lets go before the window goes,
  // as the Mac's do: a page the engine closed by itself would close its tab.
  auto& binding = EngineBinding::Get();
  base::ListValue pages;
  for (EnginePage* page : binding.LivePages()) {
    Browser* browser = binding.Browsers().Holding(page->web_contents());
    if (browser && base::EqualsCaseInsensitiveASCII(binding.Browsers().WindowOf(browser), frame->window())) {
      pages.Append(page->key());
    }
  }
  // The last browser window remembers the browser windows for the next
  // launch, and while Ohm quits every browser window closes as the last one
  // does, so the next launch reopens them all. The private window and Quick
  // Windows are never remembered.
  const bool browsing = frame->kind() == WindowKind::kBrowser;
  const bool last = browsing && (quitting_ || std::ranges::none_of(frames_, [frame](const auto& open) {
                                   return open.get() != frame && open->kind() == WindowKind::kBrowser && !open->defers_browser();
                                 }));
  bridge->CloseRequested(last, std::move(stack), std::move(pages),
                         CloseReasonName(quitting_.value_or(CloseReason::kWindow)));
  return true;
}

void DesktopHost::FrameStateChanged(DesktopFrame* frame, const base::DictValue& state) {
  if (DesktopBridge* bridge = BridgeFor(frame)) {
    if (state.FindBool("active").value_or(false)) {
      DeliverVerifiedCard(frame->window(), bridge);
    } else {
      const auto login = login_windows_.find(frame->window());
      if (login == login_windows_.end() || !login->second.card_fill_choice)
        ClearLogin(frame->window(), bridge, LoginLifecycle::kClear);
    }
    bridge->WindowState(state);
  }
}

void DesktopHost::BringForward(DesktopFrame* frame) {
  views::Widget* widget = frame->widget();
  if (widget->IsMinimized()) widget->Restore();
  widget->Show();
  widget->Activate();
}

void DesktopHost::BringAllForward(DesktopFrame* front) {
  std::vector<DesktopFrame*> order;
  for (const auto& frame : frames_) {
    if (frame.get() != front && !frame->defers_browser() && !frame->widget()->IsMinimized()) order.push_back(frame.get());
  }
  // The window used longest ago goes up first, so each one used since lands
  // above it.
  std::ranges::sort(order, std::less<>(), &DesktopFrame::activation);
  for (DesktopFrame* frame : order) frame->widget()->StackAtTop();
  if (front) BringForward(front);
}

void DesktopHost::Quit(CloseReason reason) {
  if (quitting_) return;
  quitting_ = reason;
  std::vector<views::Widget*> widgets;
  for (const auto& frame : frames_) widgets.push_back(frame->widget());
  // Each window's interface hears it closes, as its own close button does,
  // and lets its pages go before it confirms. A window already asked, whose
  // interface holds its close, hears it again for the quit.
  for (const auto& frame : frames_) frame->CancelClose();
  for (views::Widget* widget : widgets) widget->Close();
}

void DesktopHost::CloseCore() {
  if (LoginDevelopmentEnabled()) ClearProtectedPasswordClipboard();
  if (!app_) return;
  filter_updater_.reset();
  pending_page_outputs_.clear();
  side_panels_.clear();
  login_windows_.clear();
  login_replies_.clear();
  login_pages_.clear();
  core_->SetWake(app_, nullptr, nullptr);
  core_->Destroy(app_);
  app_ = 0;
  engine_ = 0;
}

bool DesktopHost::OpenJumpTask(std::string command) {
#if BUILDFLAG(IS_WIN)
  if (quitting_) return true;
  if (command == kJumpNewPrivateWindow) {
    if (started_) OpenPrivateWindow(std::nullopt);
    else launches_private_ = true;
    return started_;
  }
  if (command == kJumpNewWindow) {
    if (started_) OpenWindow();
    return started_;
  }
  // One pending task opens one Quick Window when Ohm's interface is ready.
  pending_quick_window_ = true;
  if (!started_) return false;
  if (BrowsingFrameInUse()) DeliverJumpTasks();
  else DeferBrowserForLaunch();
  return true;
#else
  return false;
#endif
}

void DesktopHost::DeliverJumpTasks() {
#if BUILDFLAG(IS_WIN)
  if (quitting_ || !pending_quick_window_ || HasDeferredBrowser()) return;
  DesktopFrame* target = nullptr;
  for (const auto& frame : frames_) {
    if (frame->kind() != WindowKind::kBrowser || frame->defers_browser() || frame->finishing()) continue;
    DesktopBridge* bridge = BridgeFor(frame.get());
    if (!bridge || !bridge->receives_taskbar_commands() || !bridge->IsJavascriptAllowed()) continue;
    if (!target || frame->activation() > target->activation()) target = frame.get();
  }
  if (!target) return;
  DesktopBridge* bridge = BridgeFor(target);
  pending_quick_window_ = false;
  bridge->RunCommand(kJumpNewQuickWindow);
#endif
}

bool DesktopHost::OfferJumpTasks(const base::ListValue& choices) {
#if BUILDFLAG(IS_WIN)
  ShellLinkItemList links;
  std::set<std::string> included;
  for (const auto& choice : choices) {
    const auto* fields = choice.GetIfDict();
    const auto* command = fields ? fields->FindString("command") : nullptr;
    const auto* title = fields ? fields->FindString("title") : nullptr;
    if (!command || !IsJumpTask(*command) || !included.insert(*command).second ||
        !title || title->empty() || title->size() > 256) {
      return false;
    }
    auto link = base::MakeRefCounted<ShellLinkItem>();
    link->set_title(base::UTF8ToUTF16(*title));
    link->GetCommandLine()->AppendSwitchASCII(kJumpTaskSwitch, *command);
    links.push_back(std::move(link));
  }
  // A development session must never publish over the installed app's list.
  if (IsInstalledProduct() && !base::Environment::Create()->HasVar("OHM_ISOLATED_SESSION") &&
      !jump_list_written_) {
    jump_list_written_ = true;
    base::ThreadPool::CreateCOMSTATaskRunner({base::MayBlock(), base::TaskPriority::USER_VISIBLE})
        ->PostTaskAndReplyWithResult(FROM_HERE, base::BindOnce(&WriteJumpList, std::move(links)),
                                    base::BindOnce([](DesktopHost* host, bool written) {
                                      host->jump_list_written_ = written;
                                    }, base::Unretained(this)));
  }
  return true;
#else
  return false;
#endif
}

bool DesktopHost::OpenLaunch(std::vector<std::string> urls) {
  // Ohm closing its windows to quit has nowhere to open them.
  if (quitting_) return true;
  const bool opens_addresses = !urls.empty();
#if BUILDFLAG(IS_WIN)
  // Each launch carrying links has its own source or clears the previous one.
  // Record it before showing a Ohm frame can change the foreground window.
  if (opens_addresses) launch_source_ = ForeignForegroundWindow();
#endif
  for (auto& url : urls) launch_opens_.push_back(std::move(url));
  // The first launch: the window it is about to open takes them.
  if (!started_) return false;
  DesktopFrame* frame = BrowsingFrameInUse();
  if (!frame) {
    if (launch_opens_.empty()) OpenWindow();
    else DeferBrowserForLaunch();
    return true;
  }
  if (!opens_addresses) {
    // Launching Ohm again while it runs brings it forward, as Windows
    // browsers come forward.
    BringForward(frame);
    return true;
  }
  // The interface decides what comes forward: the window a link opens in, or
  // a Quick Window over the app the person was in, which is kept for it.
  DeliverLaunchOpens();
  return true;
}

// Start just the routing interface. It can show this browser frame if a
// launch needs one, or open Quick Windows and discard it before it is shown.
void DesktopHost::DeferBrowserForLaunch() {
  if (HasDeferredBrowser()) return;
  auto frame = std::make_unique<DesktopFrame>(NewWindowName(), interface_profile_.get(),
                                               WindowKind::kBrowser, !has_opened_regular_window_);
  frame->set_defers_browser(true);
  frames_.push_back(std::move(frame));
}

bool DesktopHost::HasDeferredBrowser() const {
  return std::ranges::any_of(frames_, [](const auto& frame) { return frame->defers_browser() && !frame->finishing(); });
}

base::DictValue DesktopHost::DeferredLaunchRequests() {
  base::ListValue urls;
  for (const auto& url : launch_opens_) urls.Append(url);
  deferred_urls_ = launch_opens_.size();
  if (!deferred_quick_window_.has_value()) {
    deferred_quick_window_ = std::exchange(pending_quick_window_, false);
  }
  return base::DictValue().Set("urls", std::move(urls)).Set("stack", WindowStack())
      .Set("opensQuickWindow", *deferred_quick_window_);
}

void DesktopHost::FinishDeferredLaunch(DesktopFrame* frame) {
  // A launch that arrived after the routing interface took its snapshot
  // still needs a window of its own or a turn on the new browser window.
  const size_t urls = std::min(std::exchange(deferred_urls_, 0), launch_opens_.size());
  deferred_quick_window_.reset();
  launch_opens_.erase(launch_opens_.begin(), launch_opens_.begin() + urls);
  frame->Finish();
  if (quitting_ || (launch_opens_.empty() && !pending_quick_window_)) return;
  if (BrowsingFrameInUse()) {
    DeliverLaunchOpens();
    DeliverJumpTasks();
  } else {
    DeferBrowserForLaunch();
  }
}

void DesktopHost::ShowDeferredBrowser(DesktopFrame* frame) {
  frame->set_defers_browser(false);
  has_opened_regular_window_ = true;
  deferred_urls_ = 0;
  if (std::exchange(deferred_quick_window_, std::nullopt).value_or(false)) pending_quick_window_ = true;
  frame->Show(true);
}

base::DictValue DesktopHost::TakeLaunchOpens(DesktopBridge* bridge) {
  open_receivers_.insert(bridge);
  base::ListValue urls;
  if (!HasDeferredBrowser()) {
    for (std::string& url : std::exchange(launch_opens_, {})) urls.Append(std::move(url));
  }
  return base::DictValue().Set("urls", std::move(urls)).Set("stack", WindowStack());
}

void DesktopHost::DeliverLaunchOpens() {
  DesktopFrame* frame = BrowsingFrameInUse();
  DesktopBridge* bridge = frame ? BridgeFor(frame) : nullptr;
  // A window whose interface hasn't taken a launch's opens yet still boots;
  // it takes these with them.
  if (launch_opens_.empty() || HasDeferredBrowser() || !bridge || !open_receivers_.contains(bridge) ||
      !bridge->IsJavascriptAllowed()) return;
  base::DictValue opens = TakeLaunchOpens(bridge);
  bridge->OpenExternal(std::move(*opens.FindList("urls")), std::move(*opens.FindList("stack")));
}

bool DesktopHost::OfferKey(DesktopFrame* frame,
                           const input::NativeWebKeyboardEvent& event,
                           KeyStage stage,
                           const void* receiver) {
  // A command runs once, on the key going down.
  if (event.GetType() != input::NativeWebKeyboardEvent::Type::kRawKeyDown) return false;
  if (stage == KeyStage::kLetGo && PageLetGo(event)) return true;
  DesktopBridge* bridge = frame ? BridgeFor(frame) : nullptr;
  const Shortcut* shortcut = bridge ? ShortcutFor(*bridge, event) : nullptr;
  if (!shortcut) return false;
  switch (stage) {
    case KeyStage::kBeforeInterface:
      if (shortcut->yields_to_text) return false;
      break;
    case KeyStage::kBeforePage:
      if (shortcut->yields_to_text || !RunsBeforePage(*bridge, *shortcut, event, receiver)) return false;
      break;
    case KeyStage::kLetGo:
      break;
  }
  bridge->RunCommand(shortcut->command);
  return true;
}

bool DesktopHost::OfferKey(const Browser* browser, const input::NativeWebKeyboardEvent& event, KeyStage stage) {
  // A key comes from the window in use, which may show a page another
  // window opened, as windows over one Space share its pages.
  return OfferKey(started_ ? FrameInUse() : nullptr, event, stage, browser);
}

// The Views extension popup gives its document the key first. Its owning
// Ohm window handles a shortcut the document let go, even while the popup's
// own widget has focus.
bool OfferDesktopPopupKey(content::WebContents* contents, const input::NativeWebKeyboardEvent& event) {
  return DesktopHost::Get().OfferPopupKey(contents, event);
}

bool DesktopHost::OfferPopupKey(content::WebContents* contents, const input::NativeWebKeyboardEvent& event) {
  for (DesktopBridge* bridge : bridges_) {
    if (bridge->OwnsExtensionPopup(contents) && bridge->IsJavascriptAllowed()) {
      return OfferKey(FrameFor(bridge->Window()), event, KeyStage::kLetGo, contents);
    }
  }
  return false;
}

void DesktopHost::FocusLocation(const Browser* browser) {
  DesktopFrame* frame = FrameInUse();
  if (!frame || frame->finishing() || !frame->widget()->IsActive()) return;
  DesktopBridge* bridge = BridgeFor(frame);
  if (!bridge) return;
  // A page can move to another window without moving its engine Browser.
  DesktopBridge* showing = BridgeShowing(browser->tab_strip_model()->GetActiveWebContents());
  if (showing ? showing != bridge : FrameForBrowser(browser) != frame) return;
  bridge->RunCommand("openLocation");
}

bool DesktopHost::RunsBeforePage(DesktopBridge& bridge,
                                 const Shortcut& shortcut,
                                 const input::NativeWebKeyboardEvent& event,
                                 const void* receiver) {
  // How long a press waits for the page to let it go before the window shows
  // how to run the command, and how long after it a second press still runs
  // the command, as on the Mac.
  constexpr base::TimeDelta kHintDelay = base::Milliseconds(250);
  constexpr base::TimeDelta kSecondPressWindow = base::Seconds(2);
  if (shortcut.before_page) return true;
  if (!shortcut.second_press || (event.GetModifiers() & blink::WebInputEvent::kIsAutoRepeat)) return false;
  const base::TimeTicks timestamp = event.TimeStamp();
  const uintptr_t to = reinterpret_cast<uintptr_t>(receiver);
  if (kept_press_ && kept_press_->timestamp != timestamp && kept_press_->command == shortcut.command &&
      kept_press_->receiver == to && timestamp - kept_press_->timestamp <= kSecondPressWindow) {
    answered_press_ = kept_press_->timestamp;
    ForgetKeptPress();
    return true;
  }
  if (kept_press_ && kept_press_->timestamp == timestamp) return false;
  ForgetKeptPress();
  kept_press_ = KeptPress{shortcut.command, timestamp, to, bridge.Window()};
  hint_timer_.Start(FROM_HERE, kHintDelay, base::BindOnce(&DesktopHost::ShowKeptHint, base::Unretained(this)));
  return false;
}

bool DesktopHost::PageLetGo(const input::NativeWebKeyboardEvent& event) {
  if (answered_press_ == event.TimeStamp()) {
    answered_press_.reset();
    return true;
  }
  if (kept_press_ && kept_press_->timestamp == event.TimeStamp()) ForgetKeptPress();
  return false;
}

void DesktopHost::ShowKeptHint() {
  if (!kept_press_) return;
  DesktopFrame* frame = FrameFor(kept_press_->window);
  DesktopBridge* bridge = frame ? BridgeFor(frame) : nullptr;
  if (!bridge) return;
  hint_window_ = kept_press_->window;
  bridge->PageKept(kept_press_->command);
}

void DesktopHost::ForgetKeptPress() {
  kept_press_.reset();
  hint_timer_.Stop();
  if (hint_window_.empty()) return;
  DesktopFrame* frame = FrameFor(hint_window_);
  hint_window_.clear();
  if (DesktopBridge* bridge = frame ? BridgeFor(frame) : nullptr) bridge->PageKept(std::string());
}

DesktopBridge* DesktopHost::BridgeFor(const DesktopFrame* frame) const {
  for (DesktopBridge* bridge : bridges_) {
    if (base::EqualsCaseInsensitiveASCII(bridge->Window(), frame->window())) return bridge;
  }
  return nullptr;
}

// static
const Shortcut* DesktopHost::ShortcutFor(const DesktopBridge& bridge, const input::NativeWebKeyboardEvent& event) {
  // The system's own modifier (the Windows key) is never Ohm's, and AltGr
  // types characters.
  const int modifiers = event.GetModifiers();
  if (modifiers & (blink::WebInputEvent::kMetaKey | blink::WebInputEvent::kAltGrKey)) return nullptr;
  const bool control = modifiers & blink::WebInputEvent::kControlKey;
  const bool shift = modifiers & blink::WebInputEvent::kShiftKey;
  const bool alt = modifiers & blink::WebInputEvent::kAltKey;
  for (const Shortcut& shortcut : bridge.shortcuts()) {
    if (shortcut.key_code == event.windows_key_code && shortcut.control == control && shortcut.shift == shift &&
        shortcut.alt == alt) {
      return &shortcut;
    }
  }
  return nullptr;
}

void DesktopHost::AddBridge(DesktopBridge* bridge) {
  bridges_.insert(bridge);
}

void DesktopHost::RemoveBridge(DesktopBridge* bridge) {
  ForgetExternalApplication(bridge);
  ClearLogin(bridge->Window(), nullptr, LoginLifecycle::kDispose);
  std::erase_if(pending_page_outputs_, [bridge](const auto& entry) {
    return entry.second.sender == bridge;
  });
  bridges_.erase(bridge);
  open_receivers_.erase(bridge);
  std::erase_if(embedders_, [bridge](const auto& embed) { return embed.second == bridge; });
  ReleaseDownloadPrompts(bridge);
  ClosePageMenu(bridge);
}

DesktopBridge* DesktopHost::BridgeShowing(content::WebContents* contents) const {
  EnginePage* page = contents ? EngineBinding::Get().PageFor(contents) : nullptr;
  const auto found = page ? embedders_.find(page->key()) : embedders_.end();
  return found == embedders_.end() ? nullptr : found->second.get();
}

content::WebContents* DesktopHost::PageShownBy(const DesktopBridge* bridge, const std::string& page) const {
  auto& binding = EngineBinding::Get();
  if (!page.empty()) {
    const auto found = embedders_.find(base::ToUpperASCII(page));
    EnginePage* engine_page = found != embedders_.end() && found->second == bridge ? binding.Find(found->first) : nullptr;
    return engine_page ? engine_page->web_contents() : nullptr;
  }
  for (const auto& [key, embedder] : embedders_) {
    EnginePage* engine_page = embedder == bridge ? binding.Find(key) : nullptr;
    content::WebContents* contents = engine_page ? engine_page->web_contents() : nullptr;
    content::RenderWidgetHostView* view = contents ? contents->GetRenderWidgetHostView() : nullptr;
    if (view && view->HasFocus()) return contents;
  }
  return nullptr;
}

void DesktopHost::RequestExternalApplication(
    content::WebContents* contents, const GURL& url,
    const std::optional<url::Origin>& initiating_origin,
    content::WeakDocumentPtr initiator) {
  if (!started() || !url.is_valid()) return;
  auto* document = initiator.AsRenderFrameHostIfValid();
  // A new target can be empty: the originating page owns its hand-off.
  auto* source = document ? content::WebContents::FromRenderFrameHost(document) : contents;
  if (!source) return;
  if (!document) document = source->GetPrimaryMainFrame();
  if (!document || !document->IsActive()) return;
  const auto& origin = initiating_origin ? *initiating_origin : document->GetLastCommittedOrigin();
  if (origin.opaque() || origin.host().empty()) return;

  auto* bridge = BridgeShowing(source);
  auto* page = EngineBinding::Get().PageFor(source);
  if (!bridge || !bridge->IsJavascriptAllowed() || !page) return;
  const auto pending = external_applications_.find(bridge);
  if (pending != external_applications_.end() && pending->second.page == page->key() &&
      pending->second.navigation == page->navigation_revision() &&
      pending->second.source.AsRenderFrameHostIfValid()) {
    return;
  }

  const std::string request = base::Uuid::GenerateRandomV4().AsLowercaseString();
  external_applications_.insert_or_assign(
      bridge, PendingExternalApplication{request, page->key(), url, document->GetWeakDocumentPtr(),
                                         page->navigation_revision()});
  bridge->OfferExternalApplication(request, page->key(), url, origin);
}

bool DesktopHost::FinishExternalApplication(DesktopBridge* sender, const std::string& request,
                                            const GURL& approved_url) {
  const auto found = external_applications_.find(sender);
  if (found == external_applications_.end() || found->second.request != request) return false;
  auto pending = std::move(found->second);
  external_applications_.erase(found);

  if (!approved_url.is_valid() || approved_url != pending.url) return false;
  auto* contents = PageShownBy(sender, pending.page);
  auto* page = contents ? EngineBinding::Get().PageFor(contents) : nullptr;
  auto* document = pending.source.AsRenderFrameHostIfValid();
  if (!page || page->navigation_revision() != pending.navigation || !document || !document->IsActive()) {
    return false;
  }

  const GURL escaped(base::EscapeExternalHandlerValue(approved_url.spec()));
  if (!escaped.is_valid()) return false;
  // Ask Windows for its handler without bringing up a system picker. An
  // unregistered scheme, or one handled by this app itself, opens nothing.
  base::MakeRefCounted<shell_integration::DefaultSchemeClientWorker>(escaped)
      ->StartCheckIsDefaultAndGetDefaultClientName(base::BindOnce(
          [](content::WeakDocumentPtr source, const std::string& window, GURL url,
             shell_integration::DefaultWebClientState state, const std::u16string& program) {
            auto* document = source.AsRenderFrameHostIfValid();
            if (!document || !document->IsActive() || state == shell_integration::IS_DEFAULT ||
                program.empty()) {
              return;
            }
            auto* contents = content::WebContents::FromRenderFrameHost(document);
            auto* bridge = DesktopHost::Get().BridgeShowing(contents);
            if (bridge && bridge->Window() == window) platform_util::OpenExternal(url);
          },
          std::move(pending.source), sender->Window(), escaped));
  return true;
}

void DesktopHost::ForgetExternalApplication(DesktopBridge* sender) {
  external_applications_.erase(sender);
}

void DesktopHost::ShowAppMenu(DesktopFrame* frame) {
  if (DesktopBridge* bridge = BridgeFor(frame)) bridge->RunCommand("showAppMenu");
}

CoreReply DesktopHost::Create(const std::vector<uint8_t>& fingerprint, const std::vector<uint8_t>& configuration) {
  if (app_) return {OHM_OK, {}};
  CoreReply reply = core_->Create(fingerprint, configuration, &app_);
  if (reply.status != OHM_OK) return reply;
  if (!core_->EnableFilterDownloads(app_, LoginDevelopmentEnabled())) {
    LOG(ERROR) << "The native core could not enable host filter downloads";
    core_->Destroy(std::exchange(app_, 0));
    return {OHM_INTERNAL_ERROR, {}};
  }
  filter_updater_ = std::make_unique<FilterUpdater>(*this);
  core_->SetWake(app_, &DesktopHost::Wake, this);
  return reply;
}

CoreReply DesktopHost::Dispatch(DesktopBridge* sender, const std::vector<uint8_t>& intent) {
  if (!app_) return {OHM_INVALID_HANDLE, {}};
  CoreReply reply = core_->Dispatch(app_, intent);
  if (reply.status == OHM_OK) Publish(reply, sender);
  return reply;
}

CoreReply DesktopHost::HandoffPage(DesktopBridge* sender, const std::string& page,
                                  const std::string& source, const std::string& destination) {
  if (!app_) return {OHM_INVALID_HANDLE, {}};
  auto* source_frame = FrameFor(source);
  auto* target_frame = FrameFor(destination);
  auto* sender_frame = FrameFor(sender->Window());
  auto* native_page = EngineBinding::Get().Find(base::ToUpperASCII(page));
  const auto page_id = ParseGuid(page);
  const auto source_id = ParseGuid(source);
  const auto destination_id = ParseGuid(destination);
  if (!source_frame || !target_frame || target_frame->finishing() || source_frame->finishing() ||
      source_frame == target_frame || (sender_frame != source_frame && sender_frame != target_frame) ||
      !native_page || !page_id || !source_id || !destination_id || native_page->window() != GuidText(*source_id)) {
    return {OHM_INVALID_STATE, {}};
  }

  auto checked = core_->HandoffPage(app_, page, source, destination, /*commit=*/false);
  if (checked.status != OHM_OK) return checked;

  const auto move_to = [this, &page_id](const engine::Guid& window) {
    auto reply = RequestFromHost(engine::Encode(engine::PageRequest(
        engine::MovePageToWindow{.page_id = *page_id, .window_id = window})));
    return reply.status == OHM_OK && engine::Decode<bool>(reply.bytes.data(), reply.bytes.size()).value_or(false);
  };
  UpdateLoginPage(*page_id, LoginLifecycle::kClear);
  if (!move_to(*destination_id)) return {OHM_INVALID_STATE, {}};

  // Placement and any rollback belong to this browser task, even when the
  // requesting interface goes away before it can receive the reply.
  auto reply = core_->HandoffPage(app_, page, source, destination, /*commit=*/true);
  if (reply.status == OHM_OK) {
    Publish(reply, sender);
  } else if (!move_to(*source_id)) {
    LOG(ERROR) << "Ohm could not restore a page after a refused handoff";
  }
  return reply;
}

CoreReply DesktopHost::Query(const std::vector<uint8_t>& query) {
  if (!app_) return {OHM_INVALID_HANDLE, {}};
  return core_->Query(app_, query);
}

void DesktopHost::ConfigurePageSpelling(bool enabled) {
  if (!page_spelling_) page_spelling_ = std::make_unique<PageSpelling>(enabled);
}

void DesktopHost::CheckFilterLists(base::OnceCallback<void(ohm_status_t)> finished) {
  if (!filter_updater_) {
    std::move(finished).Run(OHM_INVALID_HANDLE);
    return;
  }
  filter_updater_->Check(std::move(finished));
}

CoreReply DesktopHost::RegisterEngine(const std::vector<uint8_t>& fingerprint,
                                      const std::vector<uint8_t>& registration) {
  if (!app_) return {OHM_INVALID_HANDLE, {}};
  if (engine_) return {OHM_OK, {}};
  if (LoginDevelopmentEnabled()) {
    // Prepare the core before Chromium's first committed document can ask
    // it for subscription scriptlets. An unavailable native lane leaves
    // no credential bridge in any document.
    auto* frame = FrameInUse();
    const auto window = frame ? ParseGuid(frame->window()) : std::nullopt;
    const uint64_t login = window ? core_->OpenLogin(app_, *window, login_test_root_) : 0;
    if (login) {
      login_windows_[frame->window()].handle = login;
    } else {
      login_source_.clear();
    }
  }
  const ohm_engine_binding_t table = EngineBinding::Get().Table();
  return core_->RegisterEngine(app_, fingerprint, registration, table, &engine_);
}

CoreReply DesktopHost::RestoreSession(const std::vector<uint8_t>& fingerprint,
                                      const std::vector<uint8_t>& configuration) {
  if (app_) return {OHM_INVALID_HANDLE, {}};
  return core_->Restore(fingerprint, configuration);
}

CoreReply DesktopHost::Request(DesktopBridge* sender,
                               const std::vector<uint8_t>& request) {
  const auto decoded =
      engine::Decode<engine::PageRequest>(request.data(), request.size());
  if (!decoded) {
    return {OHM_INVALID_MESSAGE, {}};
  }
  // With the credential bridge installed, arbitrary scripts, raw activity
  // reads, and synthetic page input stay unavailable to the interface.
  if (LoginDevelopmentEnabled() &&
      (std::holds_alternative<engine::AddContentScript>(*decoded) ||
       std::holds_alternative<engine::EvaluateContentScript>(*decoded) ||
       std::holds_alternative<engine::EvaluatePageScript>(*decoded) ||
       std::holds_alternative<engine::ObservePageActivity>(*decoded) ||
       std::holds_alternative<engine::ReadPageConsole>(*decoded) ||
       std::holds_alternative<engine::ReadPageNetwork>(*decoded) ||
       std::holds_alternative<engine::ClickPage>(*decoded) ||
       std::holds_alternative<engine::HoverPage>(*decoded) ||
       std::holds_alternative<engine::PressKeyInPage>(*decoded) ||
       std::holds_alternative<engine::TypeInPage>(*decoded))) {
    return {OHM_INVALID_ARGUMENT, {}};
  }
  auto checked = std::visit(
      absl::Overload{
          [&](const engine::EnterPictureInPicture& action) -> std::optional<CoreReply> {
            auto* page = PageOwnedBy(sender, GuidText(action.page_id));
            auto* player = page ? DesktopPictureInPicture::FromWebContents(page->web_contents()) : nullptr;
            return CoreReply{OHM_OK, engine::Encode(player && player->Enter(*page, action))};
          },
          [&](const engine::OpenInspector& action) -> std::optional<CoreReply> {
            auto* page = PageOwnedBy(sender, GuidText(action.page_id));
            if (!page || !CanOpenInspector(sender, *page->web_contents())) {
              return CoreReply{OHM_OK, engine::Encode(false)};
            }
            if (action.panel == engine::InspectorPanel::kNetwork) {
              DevToolsWindow::OpenDevToolsWindow(
                  page->web_contents(), DevToolsToggleAction::ShowNetworkPanel(),
                  DevToolsOpenedByAction::kMainMenuOrMainShortcut);
              const bool opened = DevToolsWindow::GetInstanceForInspectedWebContents(page->web_contents());
              return CoreReply{OHM_OK, engine::Encode(opened)};
            }
            return RequestFromHost(request);
          },
          [&](const engine::CloseInspector& action) -> std::optional<CoreReply> {
            const auto* page = PageOwnedBy(sender, GuidText(action.page_id));
            return page ? RequestFromHost(request)
                        : CoreReply{OHM_OK, engine::Encode(false)};
          },
          [&](const engine::LayoutInspector& action) -> std::optional<CoreReply> {
            const auto* page = PageOwnedBy(sender, GuidText(action.page_id));
            return page ? RequestFromHost(request)
                        : CoreReply{OHM_OK, engine::Encode(engine::InspectorLayout{})};
          },
          [&](const engine::ExportPage& action) -> std::optional<CoreReply> {
            return StartPageOutput(sender, action.page_id, action.export_id, request);
          },
          [&](const engine::CapturePage& action) -> std::optional<CoreReply> {
            return StartPageOutput(sender, action.page_id, action.capture_id, request);
          },
          [](const auto&) -> std::optional<CoreReply> { return std::nullopt; },
      },
      *decoded);
  if (checked) return std::move(*checked);
  if (const auto* hidden = std::get_if<engine::HidePage>(&*decoded)) {
    UpdateLoginPage(hidden->page_id, LoginLifecycle::kClear);
  }
  if (const auto* moved = std::get_if<engine::MovePageToWindow>(&*decoded)) {
    UpdateLoginPage(moved->page_id, LoginLifecycle::kClear);
  }
  const auto handled = std::visit(
      absl::Overload{
          [this](const engine::AddContentScript& request) -> std::optional<bool> {
            EnginePage* page = EngineBinding::Get().Find(GuidText(request.page_id));
            return page && InstallContentScript(*page, request);
          },
          [](const engine::ChooseShareSource& choice) {
            return AnswerDesktopShareChoice(choice);
          },
          [](const engine::StopMediaCapture& request) {
            return StopDesktopScreenSharing(request);
          },
          [this](const engine::MovePageToWindow& request) -> std::optional<bool> {
            DesktopFrame* frame = FrameFor(GuidText(request.window_id));
            if (!frame || frame->finishing()) return false;
            return std::nullopt;
          },
          [](const auto&) -> std::optional<bool> { return std::nullopt; },
      },
      *decoded);
  if (handled) {
    return {OHM_OK, engine::Encode(*handled)};
  }
  return RequestFromHost(request);
}

CoreReply DesktopHost::RequestFromHost(const std::vector<uint8_t>& request) {
  ohm_engine_pages_t pages = EngineBinding::Get().Pages();
  ohm_buffer_t answer{};
  CoreReply reply;
  reply.status = pages.request(pages.context, request.data(), request.size(), &answer);
  if (answer.bytes && answer.length) reply.bytes.assign(answer.bytes, answer.bytes + answer.length);
  if (answer.bytes) pages.release(pages.context, &answer);
  return reply;
}

bool DesktopHost::CanReadPageOutput(EnginePage& page) const {
  auto* contents = page.web_contents();
  return contents && (!LoginDevelopmentEnabled() ||
      (!HasFilledLogin(*contents) &&
       !content::DevToolsAgentHost::IsDebuggerAttached(contents) &&
       !DevToolsWindow::GetInstanceForInspectedWebContents(contents)));
}

CoreReply DesktopHost::StartPageOutput(DesktopBridge* sender,
                                       const engine::Guid& page_id,
                                       const engine::Guid& output,
                                       const std::vector<uint8_t>& request) {
  auto* page = PageOwnedBy(sender, GuidText(page_id));
  if (!page || !CanReadPageOutput(*page) || output == engine::Guid{} ||
      !pending_page_outputs_.try_emplace(output, sender, page_id, page->navigation_generation()).second) {
    return {OHM_OK, engine::Encode(false)};
  }
  auto reply = RequestFromHost(request);
  if (reply.status != OHM_OK ||
      !engine::Decode<bool>(reply.bytes.data(), reply.bytes.size()).value_or(false)) {
    pending_page_outputs_.erase(output);
  }
  return reply;
}

void DesktopHost::PresentPageOutput(const engine::Guid& page_id,
                                    const engine::Guid& output,
                                    const std::vector<uint8_t>& bytes,
                                    engine::EnginePresentation refused) {
  const auto pending = pending_page_outputs_.find(output);
  if (pending == pending_page_outputs_.end() || pending->second.page != page_id) return;
  const auto request = pending->second;
  pending_page_outputs_.erase(pending);
  auto* sender = request.sender.get();
  auto* page = PageOwnedBy(sender, GuidText(page_id));
  // The renderer can navigate, receive a login, or acquire a debugger while
  // export or capture is in flight. Never forward the output in those cases.
  const bool current = page && page->navigation_generation() == request.navigation &&
      CanReadPageOutput(*page);
  sender->Presentation(current ? bytes : engine::Encode(refused));
}

void DesktopHost::CaptureFailure(base::WeakPtr<DesktopBridge> sender,
                                 const std::string& page_id,
                                 const gfx::Rect& area,
                                 base::OnceCallback<void(CoreReply)> done) {
  auto* contents = sender ? sender->web_contents() : nullptr;
  auto* frame = contents ? FrameForContents(contents) : nullptr;
  auto* view = contents ? contents->GetRenderWidgetHostView() : nullptr;
  auto* page = frame && !frame->finishing() ? PageOwnedBy(sender.get(), page_id) : nullptr;
  // This is a composite of the interface. In vault development mode the same
  // surface can show a credential prompt or a page that has received a fill.
  if (LoginDevelopmentEnabled() || !page || !view || !view->IsSurfaceAvailableForCopy() ||
      area.IsEmpty() || !gfx::Rect(view->GetViewBounds().size()).Contains(area)) {
    std::move(done).Run({OHM_INVALID_ARGUMENT, {}});
    return;
  }
  view->CopyFromSurface(
      area, gfx::Size(), base::Seconds(2),
      base::BindPostTaskToCurrentDefault(base::BindOnce(
          [](DesktopHost* host, base::WeakPtr<DesktopBridge> sender, std::string page_id,
             uint64_t navigation, base::OnceCallback<void(CoreReply)> done,
             const content::CopyFromSurfaceResult& result) {
            if (!sender) return;
            if (!result.has_value() || result->bitmap.drawsNothing()) {
              std::move(done).Run({OHM_INTERNAL_ERROR, {}});
              return;
            }
            base::ThreadPool::PostTaskAndReplyWithResult(
                FROM_HERE, {base::TaskPriority::USER_VISIBLE},
                base::BindOnce(
                    [](const SkBitmap& bitmap) { return gfx::PNGCodec::EncodeBGRASkBitmap(bitmap, false); },
                    result->bitmap),
                base::BindOnce(
                    [](DesktopHost* host, base::WeakPtr<DesktopBridge> sender, std::string page_id,
                       uint64_t navigation, base::OnceCallback<void(CoreReply)> done,
                       std::optional<std::vector<uint8_t>> png) {
                      if (!sender) return;
                      auto* page = host->PageOwnedBy(sender.get(), page_id);
                      if (!page || page->navigation_generation() != navigation || !png) {
                        std::move(done).Run({OHM_INTERNAL_ERROR, {}});
                        return;
                      }
                      std::move(done).Run({OHM_OK, std::move(*png)});
                    },
                    base::Unretained(host), std::move(sender), std::move(page_id), navigation, std::move(done)));
          },
          base::Unretained(this), std::move(sender), page_id, page->navigation_generation(), std::move(done))));
}

std::optional<double> DesktopHost::ObservePageZoom(const std::string& page_id) {
  EnginePage* page = EngineBinding::Get().Find(base::ToUpperASCII(page_id));
  content::WebContents* contents = page ? page->web_contents() : nullptr;
  auto* controller = contents ? zoom::ZoomController::FromWebContents(contents) : nullptr;
  if (!controller) return std::nullopt;
  auto* observation = DesktopPageZoom::GetOrCreateForWebContents(
      contents, controller,
      base::BindRepeating(&DesktopHost::ReportPageZoom, base::Unretained(this),
                          base::ToLowerASCII(page->key())));
  return observation->Factor();
}

void DesktopHost::ReportPageZoom(const std::string& page_id, double factor) {
  for (DesktopBridge* bridge : bridges_) bridge->PageZoomChanged(page_id, factor);
}

EnginePage* DesktopHost::PageOwnedBy(DesktopBridge* sender,
                                    const std::string& page_id) {
  auto* page = EngineBinding::Get().Find(base::ToUpperASCII(page_id));
  if (!page || !page->web_contents()) {
    return nullptr;
  }
  auto* embedder = BridgeShowing(page->web_contents());
  return (embedder ? embedder == sender : page->window() == sender->Window())
             ? page
             : nullptr;
}

bool DesktopHost::InstallContentScript(EnginePage& page,
                                       const engine::AddContentScript& request) {
  auto* contents = page.web_contents();
  if (!contents) {
    return false;
  }
  auto* content = DesktopPageContent::GetOrCreateForWebContents(
      contents, page.id(),
      base::BindRepeating(
          [](DesktopHost* host, engine::EnginePresentation presentation) {
            const auto bytes = engine::Encode(presentation);
            Present(host, bytes.data(), bytes.size());
          },
          base::Unretained(this)));
  return content->Add(request);
}

CoreReply DesktopHost::InstallPageBridge(DesktopBridge* sender,
                                         const std::string& page_id,
                                         const std::string& bridge) {
  if (bridge != kCosmeticBridge && bridge != kFirstPaintBridge) {
    return {OHM_INVALID_ARGUMENT, {}};
  }
  auto* page = PageOwnedBy(sender, page_id);
  if (!core_ || !page) {
    return {OHM_INVALID_HANDLE, {}};
  }
  const bool installed = InstallContentScript(
      *page, {.page_id = page->id(),
              .source = core_->BridgeSource(bridge),
              .main_frame_only = bridge == kFirstPaintBridge});
  return {OHM_OK, engine::Encode(installed)};
}

CoreReply DesktopHost::ApplyPageCosmetics(DesktopBridge* sender,
                                          const std::string& page_id,
                                          const std::string& frame,
                                          const std::string& filters) {
  auto* page = PageOwnedBy(sender, page_id);
  if (!page || frame.empty() || frame == "main" ||
      filters.size() > kMaximumCosmeticAnswer) {
    return {OHM_INVALID_ARGUMENT, {}};
  }
  auto answer = base::JSONReader::ReadDict(filters, base::JSON_PARSE_RFC);
  if (!answer || answer->size() != 4 || !answer->FindBool("blocks").has_value() ||
      !answer->FindString("style") || !IsStringList(answer->FindList("procedural")) ||
      !IsStringList(answer->FindList("collapse"))) {
    return {OHM_INVALID_ARGUMENT, {}};
  }
  return RequestFromHost(engine::Encode(engine::PageRequest(
      engine::EvaluateContentScript{
          .page_id = page->id(),
          .evaluation_id = {},
          .source = "globalThis.__ohmCosmetics?.apply(" +
                    JsonArgument(base::Value(std::move(*answer))) + ");",
          .frame_id = frame})));
}

CoreReply DesktopHost::PickPageElement(DesktopBridge* sender,
                                       const std::string& page_id,
                                       const std::string& frame,
                                       const std::string& command,
                                       const std::string& options) {
  auto* page = PageOwnedBy(sender, page_id);
  if (!page) {
    return {OHM_INVALID_HANDLE, {}};
  }
  const auto document = picker_documents_.find(page->key());
  if (frame != "main" &&
      (document == picker_documents_.end() || document->second != frame)) {
    return {OHM_INVALID_ARGUMENT, {}};
  }
  std::string source;
  if (command == "begin") {
    if (options.size() > 128) {
      return {OHM_INVALID_ARGUMENT, {}};
    }
    auto arguments = base::JSONReader::ReadDict(options, base::JSON_PARSE_RFC);
    const std::string* accent = arguments ? arguments->FindString("accent") : nullptr;
    if (!accent || accent->size() != 7 || (*accent)[0] != '#' ||
        !std::ranges::all_of(accent->substr(1), [](char c) {
          return base::IsHexDigit(c);
        }) ||
        !arguments->FindBool("fromContextMenu").has_value() ||
        arguments->size() != 2) {
      return {OHM_INVALID_ARGUMENT, {}};
    }
    source = "globalThis.__ohmCosmetics?.pick(" +
             JsonArgument(base::Value(std::move(*arguments))) + ");";
  } else if (options.empty() && (command == "wider" || command == "narrower" ||
                                 command == "block" || command == "cancel")) {
    source = "globalThis.__ohmCosmetics?.command(" +
             JsonArgument(base::Value(command)) + ");";
  } else {
    return {OHM_INVALID_ARGUMENT, {}};
  }
  return RequestFromHost(engine::Encode(engine::PageRequest(
      engine::EvaluateContentScript{.page_id = page->id(),
                                    .evaluation_id = {},
                                    .source = std::move(source),
                                    .frame_id = frame})));
}

void DesktopHost::RunReaderMode(DesktopBridge* sender,
                                ReaderModeAction action,
                                const std::string& page_id,
                                const std::string& document_key,
                                base::OnceCallback<void(base::Value)> reply) {
  EnginePage* page = PageOwnedBy(sender, page_id);
  auto* frame = page ? page->web_contents()->GetPrimaryMainFrame() : nullptr;
  if (!frame || !frame->IsRenderFrameLive() || !frame->IsActive() ||
      !base::Uuid::ParseCaseInsensitive(document_key).is_valid()) {
    std::move(reply).Run(base::Value());
    return;
  }
  const std::string source = core_->BridgeSource("desktop_reader");
  if (source.empty()) {
    std::move(reply).Run(base::Value());
    return;
  }
  const char* operation = "probe";
  if (action == ReaderModeAction::kShow) operation = "show";
  if (action == ReaderModeAction::kHide) operation = "hide";
  const std::string script = "((operation, documentKey) => {\n" + source +
      "\n})(" + JsonArgument(base::Value(operation)) + ", " +
      JsonArgument(base::Value(document_key)) + ")";
  frame->ExecuteJavaScriptInIsolatedWorld(
      base::UTF8ToUTF16(script),
      base::BindOnce(
          [](content::WeakDocumentPtr document,
             base::OnceCallback<void(base::Value)> reply, base::Value result) {
            auto* frame = document.AsRenderFrameHostIfValid();
            if (!frame || !frame->IsInPrimaryMainFrame()) {
              std::move(reply).Run(base::Value());
              return;
            }
            // The article is drawn in the isolated world. Only the Reader
            // control's state and the document token go back to the shell.
            const auto* state = result.GetIfDict();
            const std::string* key = state ? state->FindString("key") : nullptr;
            const auto active = state ? state->FindBool("isActive") : std::nullopt;
            if (key && base::Uuid::ParseCaseInsensitive(*key).is_valid() && active) {
              std::move(reply).Run(base::Value(base::DictValue().Set("key", *key).Set("isActive", *active)));
              return;
            }
            std::move(reply).Run(result.is_bool() && !result.GetBool()
                                     ? base::Value(false) : base::Value());
          },
          frame->GetWeakDocumentPtr(), std::move(reply)),
      kContentWorldID);
}

bool DesktopHost::HasFilledLogin(content::WebContents& contents) const {
  return FilledLoginDocument::GetForCurrentDocument(contents.GetPrimaryMainFrame()) != nullptr;
}

bool DesktopHost::CanOpenInspector(const DesktopBridge* sender,
                                   content::WebContents& contents) const {
  return BridgeShowing(&contents) == sender && !HasFilledLogin(contents);
}

#if BUILDFLAG(IS_WIN)
namespace {

class DesktopAuthenticationPrompt final : public content::LoginDelegate {
 public:
  explicit DesktopAuthenticationPrompt(base::OnceClosure cancelled)
      : cancelled_(std::move(cancelled)) {}

 private:
  base::ScopedClosureRunner cancelled_;
};

}  // namespace

// The prompt belongs to one live URLLoader challenge. Saving waits for both
// the private network verdict and the commit of that same request.
class DesktopHttpAuthentication final
    : public content::WebContentsUserData<DesktopHttpAuthentication>,
      public content::WebContentsObserver {
 public:
  ~DesktopHttpAuthentication() override { Clear(); }

  static std::unique_ptr<content::LoginDelegate> Present(
      content::WebContents& contents, const net::AuthChallengeInfo& question,
      const content::GlobalRequestID& request, const GURL& url, bool first_attempt,
      content::LoginDelegate::QuerySecureTransport* query,
      content::LoginDelegate::SubmitWithProof* submit,
      content::LoginDelegate::LoginAuthRequiredCallback reply) {
    const auto method = EnginePrompts::SchemeOf(question);
    if (!DesktopHost::Get().LoginDevelopmentEnabled() || question.is_proxy ||
        !method || question.challenger != url::SchemeHostPort(url) ||
        !EngineBinding::Get().PageFor(&contents)) {
      return nullptr;
    }

    CreateForWebContents(&contents);
    auto* auth = FromWebContents(&contents);
    auth->Clear();
    auth->request_ = request;
    auth->url_ = url;
    auth->presentation_deadline_ = base::TimeTicks::Now() + base::Seconds(2);
    auth->reply_ = std::move(reply);
    auth->submit_ = std::move(*submit);
    const auto weak = auth->weak_.GetWeakPtr();
    std::move(*query).Run(base::BindOnce(&DesktopHttpAuthentication::Ask, weak,
                                        question, *method, !first_attempt));
    return std::make_unique<DesktopAuthenticationPrompt>(
        base::BindOnce(&DesktopHttpAuthentication::DelegateClosed, weak));
  }

 private:
  friend class content::WebContentsUserData<DesktopHttpAuthentication>;
  explicit DesktopHttpAuthentication(content::WebContents* contents)
      : content::WebContentsUserData<DesktopHttpAuthentication>(*contents),
        content::WebContentsObserver(contents) {}

  content::WebContents& Contents() { return GetWebContents(); }

  void DidStartNavigation(content::NavigationHandle* navigation) override {
    if (navigation->IsInPrimaryMainFrame() && !navigation->IsSameDocument()) Clear();
  }

  void DidFinishNavigation(content::NavigationHandle* navigation) override {
    if (!waiting_for_proof_ || !navigation->IsInPrimaryMainFrame() ||
        navigation->IsSameDocument() || !navigation->HasCommitted() ||
        !navigation->GetResponseHeaders() ||
        navigation->GetGlobalRequestID() != request_) {
      return;
    }
    const auto& ssl = navigation->GetSSLInfo();
    const int status = navigation->GetResponseHeaders()->response_code();
    if (navigation->IsErrorPage() || navigation->GetURL() != url_ ||
        navigation->GetRedirectChain().size() != 1 || navigation->WasResponseCached() ||
        status < 200 || status >= 300 || !ssl || !ssl->cert ||
        net::IsCertStatusError(ssl->cert_status)) {
      Clear();
      return;
    }
    committed_ = true;
    MaybeSave();
  }

  bool HasPrivatePromptChannel() {
    return !content::DevToolsAgentHost::IsDebuggerAttached(&Contents()) &&
        !DevToolsWindow::GetInstanceForInspectedWebContents(&Contents());
  }

  DesktopFrame* Frame() {
    if (Contents().GetVisibility() != content::Visibility::VISIBLE || !HasPrivatePromptChannel()) {
      return nullptr;
    }
    auto* frame = DesktopHost::Get().FrameShowing(&Contents());
    return frame && !frame->finishing() && (window_.empty() || frame->window() == window_)
        ? frame : nullptr;
  }

  DesktopFrame* VaultFrame(bool require_active) {
    auto& host = DesktopHost::Get();
    auto* page = EngineBinding::Get().PageFor(&Contents());
    return page && Frame() ? host.LoginFrame(*page, host.BridgeShowing(&Contents()), require_active) : nullptr;
  }

  void Ask(const net::AuthChallengeInfo& question, engine::AuthenticationScheme method,
           bool retry, bool secure, bool can_prove) {
    auto* frame = Frame();
    if (!frame && WaitForPresentation(question, method, retry, secure, can_prove)) return;
    if (!frame || !frame->widget()->IsActive()) {
      Clear();
      return;
    }
    window_ = frame->window();
    const GURL origin = question.challenger.GetURL();
    std::optional<std::string> saving_space;
    auto& host = DesktopHost::Get();
    if (can_prove && host.core_->HasHttpAuthentication() && VaultFrame(true)) {
      auto* page = EngineBinding::Get().PageFor(&Contents());
      page_ = page->id();
      auto& window = host.login_windows_[window_];
      if (!window.handle) {
        if (const auto id = ParseGuid(window_)) {
          window.handle = host.core_->OpenLogin(host.app_, *id, host.login_test_root_);
        }
      }
      login_ = window.handle;
      if (login_) {
        engine::WireWriter context;
        engine::Write(context, page_);
        engine::Write(context, origin.GetScheme());
        engine::Write(context, origin.HostNoBrackets());
        engine::Write(context, static_cast<int32_t>(question.challenger.port()));
        engine::Write(context, static_cast<int32_t>(method));
        engine::Write(context, question.realm);
        engine::Write(context, retry);
        std::optional<net::AuthCredentials> stored;
        saving_space = host.core_->BeginHttpAuthentication(
            login_, context.Take(), &stored,
            [](void* target, const uint8_t* user, size_t user_length,
               const uint8_t* password, size_t password_length) -> ohm_status_t {
              auto* credentials = static_cast<std::optional<net::AuthCredentials>*>(target);
              auto username = base::UTF8ToUTF16(user_length
                  ? std::string_view(reinterpret_cast<const char*>(user), user_length) : std::string_view());
              auto secret = base::UTF8ToUTF16(std::string_view(reinterpret_cast<const char*>(password), password_length));
              credentials->emplace(username, secret);
              ::SecureZeroMemory(secret.data(), secret.size() * sizeof(char16_t));
              return OHM_OK;
            });
        if (stored) {
          SendWithProof(*stored);
          return;
        }
      }
    }
    dialog_ = ShowHttpAuthenticationPanel(
        frame->widget(), base::UTF8ToUTF16(question.challenger.Serialize()),
        base::UTF8ToUTF16(question.realm.substr(0, 1024)), secure, retry,
        saving_space ? base::UTF8ToUTF16(*saving_space) : std::u16string(),
        base::BindOnce(&DesktopHttpAuthentication::Answer, weak_.GetWeakPtr(), saving_space.has_value()));
  }

  bool WaitForPresentation(const net::AuthChallengeInfo& question, engine::AuthenticationScheme method,
                           bool retry, bool secure, bool can_prove) {
    if (base::TimeTicks::Now() >= presentation_deadline_ || !HasPrivatePromptChannel()) return false;
    auto* page = EngineBinding::Get().PageFor(&Contents());
    auto* frame = page ? DesktopHost::Get().FrameFor(page->window()) : nullptr;
    if (!frame || frame->finishing() || !frame->widget()->IsActive() ||
        (!window_.empty() && frame->window() != window_)) {
      return false;
    }
    // A fast first response can ask for credentials before the interface has
    // attached the page. Keep this challenge pending while its owner presents
    // it. Ask rechecks the actual visible page before opening the vault.
    window_ = frame->window();
    base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
        FROM_HERE, base::BindOnce(&DesktopHttpAuthentication::Ask, weak_.GetWeakPtr(),
                                  question, method, retry, secure, can_prove),
        base::Milliseconds(50));
    return true;
  }

  void Answer(bool allows_saving, bool answered, std::u16string username, std::u16string password, bool save) {
    const bool current = answered && Frame() && (!login_ || VaultFrame(false));
    std::optional<net::AuthCredentials> credentials;
    if (current) credentials.emplace(username, password);
    ::SecureZeroMemory(password.data(), password.size() * sizeof(char16_t));
    // Let the dialog's native callback unwind before sending the answer or
    // dismissing the prompt.
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(&DesktopHttpAuthentication::SendAnswer, weak_.GetWeakPtr(),
                                  allows_saving && save, std::move(credentials)));
  }

  void SendAnswer(bool save, std::optional<net::AuthCredentials> credentials) {
    if (!credentials || !Frame() || (login_ && !VaultFrame(false))) {
      Clear();
      return;
    }
    if (save) {
      std::string username;
      std::string secret;
      const auto& user = credentials->username();
      const auto& password = credentials->password();
      const bool supported = base::UTF16ToUTF8(user.data(), user.size(), &username) &&
          username.find(':') == std::string::npos &&
          base::UTF16ToUTF8(password.data(), password.size(), &secret);
      if (supported) {
        DesktopHost::Get().core_->SubmitHttpAuthentication(login_, page_, username, secret);
      }
      ::SecureZeroMemory(secret.data(), secret.size());
      if (supported) {
        SendWithProof(*credentials);
        return;
      }
    }
    auto reply = std::move(reply_);
    Clear();
    std::move(reply).Run(credentials);
  }

  void SendWithProof(const net::AuthCredentials& credentials) {
    reply_.Reset();
    waiting_for_proof_ = true;
    expiry_.Start(FROM_HERE, kLoginOfferLifetime,
                  base::BindOnce(&DesktopHttpAuthentication::Clear, weak_.GetWeakPtr(), false));
    std::move(submit_).Run(credentials, base::BindOnce(
        &DesktopHttpAuthentication::OnProof, weak_.GetWeakPtr()));
  }

  void OnProof(bool accepted) {
    if (!accepted) {
      Clear();
      return;
    }
    verified_ = true;
    MaybeSave();
  }

  void MaybeSave() {
    if (verified_ && committed_) {
      Clear(VaultFrame(true) && Contents().GetLastCommittedURL() == url_);
    }
  }

  void DelegateClosed() {
    if (!verified_) Clear();
  }

  void Clear(bool succeeded = false) {
    weak_.InvalidateWeakPtrs();
    expiry_.Stop();
    dialog_.RunAndReset();
    auto reply = std::move(reply_);
    submit_.Reset();
    waiting_for_proof_ = false;
    committed_ = false;
    verified_ = false;
    window_.clear();
    if (const uint64_t login = std::exchange(login_, 0)) {
      if (auto* core = DesktopHost::Get().core_.get()) {
        core->FinishHttpAuthentication(login, page_, succeeded);
      }
    }
    if (reply) std::move(reply).Run(std::nullopt);
  }

  GURL url_;
  content::GlobalRequestID request_;
  base::TimeTicks presentation_deadline_;
  std::string window_;
  content::LoginDelegate::LoginAuthRequiredCallback reply_;
  content::LoginDelegate::SubmitWithProof submit_;
  base::ScopedClosureRunner dialog_;
  base::OneShotTimer expiry_;
  engine::Guid page_{};
  uint64_t login_ = 0;
  bool waiting_for_proof_ = false;
  bool committed_ = false;
  bool verified_ = false;
  base::WeakPtrFactory<DesktopHttpAuthentication> weak_{this};
  WEB_CONTENTS_USER_DATA_KEY_DECL();
};

WEB_CONTENTS_USER_DATA_KEY_IMPL(DesktopHttpAuthentication);

std::unique_ptr<content::LoginDelegate> PresentDesktopHttpAuthentication(
    content::WebContents& contents, const net::AuthChallengeInfo& question,
    const content::GlobalRequestID& request, const GURL& url, bool first_attempt,
    content::LoginDelegate::QuerySecureTransport* query,
    content::LoginDelegate::SubmitWithProof* submit,
    content::LoginDelegate::LoginAuthRequiredCallback reply) {
  return DesktopHttpAuthentication::Present(contents, question, request, url, first_attempt,
                                            query, submit, std::move(reply));
}
#endif

void DesktopHost::InstallLogin(EnginePage& page, DesktopFrame* frame) {
  if (!LoginDevelopmentEnabled() || !app_ || page.is_private() ||
      !page.web_contents() || !frame || frame->kind() != WindowKind::kBrowser ||
      frame->finishing()) {
    return;
  }
  const auto window = ParseGuid(frame->window());
  if (!window) {
    return;
  }
  auto& session = login_windows_[frame->window()];
  if (!session.handle) {
    session.handle = core_->OpenLogin(app_, *window, login_test_root_);
  }
  if (!session.handle || login_pages_.contains(page.key())) {
    return;
  }
  // The engine injects registered sources once per document. This bridge is
  // inert on internal pages, HTTP and frames, even during a page's first load.
  if (InstallContentScript(
          page, {.page_id = page.id(),
                 .source = "if (window === window.top && location.protocol === 'https:') {\n" +
                           login_source_ + "\n}",
                 .main_frame_only = true})) {
    auto can_use_page = base::BindRepeating(
        [](DesktopHost* host, EnginePage* page) {
          return host->LoginFrame(*page, host->BridgeShowing(page->web_contents())) != nullptr;
        },
        base::Unretained(this), base::Unretained(&page));
    login_pages_.emplace(page.key(), std::make_unique<DesktopLoginPage>(
                                         page.web_contents(), std::move(can_use_page)));
  }
}

DesktopFrame* DesktopHost::LoginFrame(const EnginePage& page,
                                      DesktopBridge* sender,
                                      bool require_active) const {
  auto* contents = page.web_contents();
  if (!sender || !sender->IsJavascriptAllowed() || !contents ||
      page.is_private() ||
      contents->GetVisibility() != content::Visibility::VISIBLE ||
      BridgeShowing(contents) != sender) {
    return nullptr;
  }
  // A debugger on the page could inspect or change the credential world.
  if (content::DevToolsAgentHost::IsDebuggerAttached(contents) ||
      DevToolsWindow::GetInstanceForInspectedWebContents(contents)) {
    return nullptr;
  }
  auto* frame = FrameShowing(contents);
  if (!frame || frame->kind() != WindowKind::kBrowser ||
      (require_active && !frame->widget()->IsActive())) {
    return nullptr;
  }
  auto* profile = Profile::FromBrowserContext(contents->GetBrowserContext());
  const auto* pref = profile->GetOriginalProfile()->GetPrefs()->FindPreference(
      password_manager::prefs::kCredentialsEnableService);
  return pref && !pref->IsExtensionControlled() ? frame : nullptr;
}

void DesktopHost::ReceiveLoginReport(const engine::ContentMessagePosted& report) {
  auto* page = EngineBinding::Get().Find(GuidText(report.page_id));
  if (!page || !page->web_contents()) {
    return;
  }
  const auto observed = login_pages_.find(page->key());
  if (observed == login_pages_.end()) {
    return;
  }
  auto* sender = BridgeShowing(page->web_contents());
  auto* frame = LoginFrame(*page, sender, /*require_active=*/false);
  if (!frame || !MatchesMainDocument(page->web_contents(), report.frame)) {
    UpdateLoginPage(page->id(), LoginLifecycle::kClear);
    return;
  }
  const auto session = login_windows_.find(frame->window());
  if (session == login_windows_.end()) {
    return;
  }
  auto& login = session->second;
  if (!frame->widget()->IsActive()) {
    if (!login.card_fill_choice || login.page != page->id())
      UpdateLoginPage(page->id(), LoginLifecycle::kClear);
    return;
  }
  if (login.page != engine::Guid{} && login.page != page->id()) {
    ClearLogin(sender, LoginLifecycle::kClear);
  }
  login.page = page->id();
  auto* view = page->web_contents()->GetRenderWidgetHostView();
  auto* focused = page->web_contents()->GetFocusedFrame();
  const bool fresh_page_input = view && view->HasFocus() && focused &&
                                focused->IsInPrimaryMainFrame() && observed->second->HasInput();
  PresentLogin(sender, *page, report.frame, core_->ReportLogin(
      login.handle, LoginContext(page->id(), report.frame, fresh_page_input), report.body));
}

void DesktopHost::PresentLogin(DesktopBridge* sender,
                               EnginePage& page,
                               const engine::ContentFrame& frame,
                               const CoreReply& reply) {
  if (reply.status == OHM_EMPTY) {
    return;
  }
  if (reply.status != OHM_OK) {
    ClearLogin(sender, LoginLifecycle::kClear);
    return;
  }
  auto& login = login_windows_.at(sender->Window());
  engine::WireReader reader(reply.bytes.data(), reply.bytes.size());
  uint64_t revision = 0;
  bool deferred = false;
  std::string held_form;
  std::string key;
  std::string redacted;
  if (!engine::Read(reader, revision) || !engine::Read(reader, held_form) ||
      !engine::Read(reader, key) || !engine::Read(reader, deferred) ||
      !engine::Read(reader, redacted) || !reader.AtEnd()) {
    ClearLogin(sender, LoginLifecycle::kClear);
    return;
  }
  if (!key.empty()) {
    if (key == "choose") {
      const auto observed = login_pages_.find(page.key());
      if (observed == login_pages_.end() || !observed->second->TakeKeyboardChoice()) {
        return;
      }
      login.choice_input = base::TimeTicks::Now();
    }
    sender->LoginKey(key);
    return;
  }
  if (login.held_form != held_form || login.frame.id != frame.id) {
    HoldLoginKeys(login.page, login.frame, login.held_form, false);
    HoldLoginKeys(page.id(), frame, held_form, true);
    login.held_form = std::move(held_form);
  }
  login.frame = frame;
  login.navigation = page.navigation_generation();
  const bool keeps_offer = login.has_offer && redacted != "null" && login.offer_revision == revision;
  login.offer_revision = revision;
  login.has_offer = redacted != "null";
  const auto offer = base::JSONReader::ReadDict(redacted, base::JSON_PARSE_RFC);
  login.address_offer = offer && offer->FindBool("isAddress").value_or(false);
  login.card_offer = offer && offer->FindBool("isCard").value_or(false);
  login.address_save.reset();
  login.card_save.reset();
  if ((login.address_offer || login.card_offer) && login.held_form.empty()) {
    if (const auto* choices = offer->FindList("choices"); choices && !choices->empty()) {
      if (const auto* primary = choices->front().GetIfDict()) {
        if (const auto* handle = primary->FindString("handle")) {
          auto& save = login.card_offer ? login.card_save : login.address_save;
          save = ParseGuid(*handle);
        }
      }
    }
  }
  if (!keeps_offer) {
    login.card_fill_choice.reset();
    login.card_verified = false;
    login.cancel_card_verification.RunAndReset();
    login.choice_input = base::TimeTicks();
  }
  if (!login.has_offer || deferred) {
    login.expiry.Stop();
  } else if (!keeps_offer) {
    login.expiry.Start(
        FROM_HERE, kLoginOfferLifetime,
        base::BindOnce(&DesktopHost::ExpireLoginOffer, base::Unretained(this), page.id()));
  }
  const double zoom = blink::ZoomLevelToZoomFactor(
      content::HostZoomMap::GetZoomLevel(page.web_contents()));
  sender->LoginOffer(page.key(), zoom, redacted);
}

void DesktopHost::ExpireLoginOffer(const engine::Guid& page_id) {
  auto* page = EngineBinding::Get().Find(GuidText(page_id));
  auto* sender = page && page->web_contents() ? BridgeShowing(page->web_contents()) : nullptr;
  if (page && sender && LoginFrame(*page, sender)) {
    const auto session = login_windows_.find(sender->Window());
    if (session != login_windows_.end()) {
      auto& login = session->second;
      if ((login.card_save || login.address_save) && login.page == page_id &&
          page->navigation_generation() == login.navigation &&
          MatchesMainDocument(page->web_contents(), login.frame)) {
        const auto reply = core_->ReportLogin(
            login.handle, LoginContext(page_id, login.frame, false), {});
        if (reply.status != OHM_EMPTY) {
          PresentLogin(sender, *page, login.frame, reply);
        } else {
          // The core's candidate timer can settle just after the host timer.
          login.expiry.Start(
              FROM_HERE, base::Milliseconds(50),
              base::BindOnce(&DesktopHost::ExpireLoginOffer, base::Unretained(this), page_id));
        }
        return;
      }
    }
  }
  UpdateLoginPage(page_id, LoginLifecycle::kClear);
}

void DesktopHost::ObserveLoginInput(DesktopBridge* sender,
                                    const blink::WebInputEvent& event,
                                    input::InputEventSource source) {
  if (!LoginDevelopmentEnabled() ||
      !IsLoginActivation(event, source, /*choosing=*/true)) {
    return;
  }
  const auto session = login_windows_.find(sender->Window());
  if (session == login_windows_.end() || !session->second.has_offer) {
    return;
  }
  auto* page = EngineBinding::Get().Find(GuidText(session->second.page));
  // A click in the interface can answer an offer in this active window.
  // Capture and the page's Return shortcut use the page widget instead.
  if (page && LoginFrame(*page, sender)) {
    session->second.choice_input = base::TimeTicks::Now();
  }
}

void DesktopHost::ClearLogin(DesktopBridge* sender, LoginLifecycle change) {
  if (sender && LoginDevelopmentEnabled()) {
    ClearLogin(sender->Window(), sender, change);
  }
}

void DesktopHost::ClearLogin(const std::string& window,
                             DesktopBridge* sender,
                             LoginLifecycle change) {
  const auto session = login_windows_.find(window);
  if (session == login_windows_.end()) {
    return;
  }
  auto& login = session->second;
  HoldLoginKeys(login.page, login.frame, login.held_form, false);
  login.held_form.clear();
  if (login.handle) {
    core_->UpdateLogin(login.handle, change);
  }
  if (sender && login.has_offer && change != LoginLifecycle::kDispose) {
    sender->LoginOffer(GuidText(login.page), 1.0, "null");
  }
  login.has_offer = false;
  login.card_offer = false;
  login.card_save.reset();
  login.card_fill_choice.reset();
  login.card_verified = false;
  login.cancel_card_verification.RunAndReset();
  login.address_offer = false;
  login.address_save.reset();
  login.validating_save = false;
  login.choice_input = base::TimeTicks();
  login.expiry.Stop();
  std::erase_if(login_replies_, [&window, change](const auto& item) {
    return item.second.window == window &&
           (item.second.save_choice || change == LoginLifecycle::kDispose);
  });
  if (change == LoginLifecycle::kDispose) {
    login_windows_.erase(session);
  } else if (change == LoginLifecycle::kClear) {
    login.page = {};
  }
}

void DesktopHost::HoldLoginKeys(const engine::Guid& page_id,
                                const engine::ContentFrame& frame,
                                const std::string& form,
                                bool hold) {
  if (form.empty()) {
    return;
  }
  auto* page = EngineBinding::Get().Find(GuidText(page_id));
  if (!page || !page->web_contents() ||
      !MatchesMainDocument(page->web_contents(), frame)) {
    return;
  }
  page->Answer(engine::EvaluateContentScript{
      .page_id = page->id(),
      .evaluation_id = {},
      .source = "globalThis.__ohmCredentialBridge?.holdKeys(" +
                JsonArgument(base::Value(form)) + (hold ? ",true,true);" : ",false);"),
      .frame_id = frame.id});
}

void DesktopHost::UpdateLoginPage(const engine::Guid& page,
                                  LoginLifecycle change) {
  std::erase_if(login_replies_, [&page](const auto& item) {
    return item.second.page == page;
  });
  for (auto& [window, login] : login_windows_) {
    if (login.page != page) {
      continue;
    }
    auto* frame = FrameFor(window);
    ClearLogin(window, frame ? BridgeFor(frame) : nullptr, change);
  }
}

bool DesktopHost::LoginManagementEnabled() const {
  return LoginDevelopmentEnabled() && core_ && core_->HasLoginManagement();
}

bool DesktopHost::CardsEnabled() const {
#if BUILDFLAG(IS_WIN)
  return LoginManagementEnabled() && core_->HasCards();
#else
  return false;
#endif
}

CoreReply DesktopHost::ManageCards(DesktopBridge* sender) {
#if BUILDFLAG(IS_WIN)
  const auto window = sender->Window();
  auto* frame = FrameFor(window);
  if (!CardsEnabled() || !frame || BridgeFor(frame) != sender || !frame->widget()->IsActive())
    return {OHM_EMPTY, {}};
  const auto login = LoginManagementSession(window);
  if (!login) return {OHM_EMPTY, {}};
  ShowCardPanel(frame->widget(), core_.get(), base::BindRepeating(
      [](DesktopHost* host, const std::string& window, uint64_t login) -> uint64_t {
        return host->LoginManagementSession(window) == login ? login : 0;
      }, base::Unretained(this), window, login));
  return {OHM_OK, {}};
#else
  return {OHM_EMPTY, {}};
#endif
}

bool DesktopHost::AddressesEnabled() const {
#if BUILDFLAG(IS_WIN)
  return LoginManagementEnabled() && core_->HasAddresses();
#else
  return false;
#endif
}

CoreReply DesktopHost::ManageAddresses(DesktopBridge* sender) {
#if BUILDFLAG(IS_WIN)
  const auto window = sender->Window();
  auto* frame = FrameFor(window);
  if (!AddressesEnabled() || !frame || BridgeFor(frame) != sender || !frame->widget()->IsActive())
    return {OHM_EMPTY, {}};
  const auto login = LoginManagementSession(window);
  if (!login) return {OHM_EMPTY, {}};
  ShowAddressPanel(frame->widget(), core_.get(), base::BindRepeating(
      [](DesktopHost* host, const std::string& window, uint64_t login) -> uint64_t {
        return host->LoginManagementSession(window) == login ? login : 0;
      }, base::Unretained(this), window, login));
  return {OHM_OK, {}};
#else
  return {OHM_EMPTY, {}};
#endif
}

bool DesktopHost::LoginFilesEnabled() const {
  return LoginManagementEnabled() && core_->HasLoginFiles();
}

CoreLibrary* DesktopHost::LoginFileAccess(DesktopBridge* sender, uint64_t* session, bool require_active) {
  if (!LoginFilesEnabled()) return nullptr;
  auto* frame = FrameFor(sender->Window());
  if (!frame || BridgeFor(frame) != sender || (require_active && !frame->widget()->IsActive()))
    return nullptr;
  *session = LoginManagementSession(sender->Window());
  return *session ? core_.get() : nullptr;
}

void DesktopHost::ReplaceEngineAutofillPage(content::WebContents* contents) {
  auto* page = EngineBinding::Get().PageFor(contents);
  if (!page || page->is_private()) return;
  auto* frame = FrameFor(page->window());
  if (!frame || frame->kind() != WindowKind::kBrowser) return;
  if (auto* bridge = BridgeFor(frame)) {
    const auto& previous = contents->GetLastCommittedURL();
    bridge->ReplaceEngineAutofillPage(page->key(), previous.is_empty() || previous.IsAboutBlank());
  }
}

uint64_t DesktopHost::LoginManagementSession(const std::string& window) {
  const auto* frame = FrameFor(window);
  if (!LoginManagementEnabled() || !app_ || !frame || frame->finishing() ||
      frame->kind() != WindowKind::kBrowser) {
    return 0;
  }
  auto& login = login_windows_[window];
  if (!login.handle) {
    const auto id = ParseGuid(window);
    if (id) login.handle = core_->OpenLogin(app_, *id, login_test_root_);
  }
  return login.handle;
}

std::optional<std::string> DesktopHost::LoginUnlockName(const std::string& window,
                                                       const std::string& space,
                                                       const std::string& request) {
  const auto space_id = ParseGuid(space);
  const auto request_id = ParseGuid(request);
  auto* frame = FrameFor(window);
  const auto login = LoginManagementSession(window);
  if (!login || !space_id || !request_id || !frame || !frame->widget()->IsActive()) {
    return std::nullopt;
  }
  return core_->LoginUnlockName(login, *space_id, *request_id);
}

bool DesktopHost::AttestLoginUnlock(const std::string& window,
                                    const std::string& space,
                                    const std::string& request) {
  const auto space_id = ParseGuid(space);
  const auto request_id = ParseGuid(request);
  const auto login = LoginManagementSession(window);
  return login && space_id && request_id && core_->AttestLoginUnlock(login, *space_id, *request_id);
}

CoreReply DesktopHost::ListLogins(DesktopBridge* sender,
                                   const std::string& space,
                                   std::string_view filter) {
  const auto login = LoginManagementSession(sender->Window());
  const auto id = space.empty() ? std::optional(engine::Guid{}) : ParseGuid(space);
  if (!login) return {OHM_INVALID_HANDLE, {}};
  if (!id) return {OHM_INVALID_ARGUMENT, {}};
  return core_->ListLogins(login, *id, filter);
}

void DesktopHost::ManageLogins(DesktopBridge* sender,
                               PasswordAction action,
                               std::string selection,
                               LoginActionDone done) {
  const auto window = sender->Window();
  const auto login = LoginManagementSession(window);
  auto* frame = FrameFor(window);
  const auto verification = base::CommandLine::ForCurrentProcess()->GetSwitchValueASCII(
      "ohm-develop-login-verification");
  const bool test_verification = verification == "allow" || verification == "deny";
  if (!login || !frame || BridgeFor(frame) != sender ||
      (!frame->widget()->IsActive() && !test_verification) ||
      selection.empty() || selection.size() > 512 * 1024) {
    std::move(done).Run(OHM_INVALID_ARGUMENT);
    return;
  }
  ShowPasswordPanel(
      frame->widget(), core_.get(),
      base::BindRepeating(
          [](DesktopHost* host, const std::string& window, uint64_t login) -> uint64_t {
            const auto current = host->LoginManagementSession(window);
            return current == login ? login : 0;
          },
          base::Unretained(this), window, login),
      action, std::move(selection), std::move(done));
}

CoreReply DesktopHost::AnswerLogin(DesktopBridge* sender,
                                   const std::string& choice) {
  if (choice.empty()) {
    ClearLogin(sender, LoginLifecycle::kClear);
    return {OHM_OK, {}};
  }
  const auto session = login_windows_.find(sender->Window());
  if (session == login_windows_.end() || !session->second.has_offer) {
    return {OHM_EMPTY, {}};
  }
  auto& login = session->second;
  if (login.validating_save || login.card_fill_choice) {
    return {OHM_EMPTY, {}};
  }
  const auto id = ParseGuid(choice);
  auto* page = EngineBinding::Get().Find(GuidText(login.page));
  if (!id || !page || !LoginFrame(*page, sender) ||
      page->navigation_generation() != login.navigation ||
      !MatchesMainDocument(page->web_contents(), login.frame)) {
    ClearLogin(sender, LoginLifecycle::kClear);
    return {OHM_EMPTY, {}};
  }
  if (!FreshLoginInput(std::exchange(login.choice_input, base::TimeTicks()))) {
    return {OHM_EMPTY, {}};
  }
  if (login.card_offer && !login.held_form.empty()) return VerifyCardFill(sender, *id);
  if (login.held_form.empty() && !login.address_offer && !login.card_offer) {
    login.validating_save = EvaluateLogin(
        *page, login.frame,
        "return globalThis.__ohmCredentialBridge?.canSaveVisibleLogin() ?? false;",
        *id);
    if (!login.validating_save) {
      ClearLogin(sender, LoginLifecycle::kClear);
      return {OHM_EMPTY, {}};
    }
    return {OHM_OK, {}};
  }
  return {DeliverLogin(sender, *id), {}};
}

CoreReply DesktopHost::VerifyCardFill(DesktopBridge* sender, const engine::Guid& choice) {
#if BUILDFLAG(IS_WIN)
  const auto window = sender->Window();
  auto* frame = FrameFor(window);
  if (!frame || !frame->widget()->IsActive()) return {OHM_EMPTY, {}};
  auto& login = login_windows_.at(window);
  login.card_fill_choice = choice;
  login.expiry.Start(
      FROM_HERE, kCardVerificationLifetime,
      base::BindOnce(&DesktopHost::UpdateLoginPage, base::Unretained(this),
                     login.page, LoginLifecycle::kClear));
  login.cancel_card_verification = VerifyPasswordFile(
      frame->widget(), u"Authenticate to fill your payment card.",
      base::BindOnce(&DesktopHost::CardVerificationFinished, base::Unretained(this), window, login.offer_revision));
  return {OHM_OK, {}};
#else
  return {OHM_EMPTY, {}};
#endif
}

void DesktopHost::CardVerificationFinished(const std::string& window, uint64_t revision, bool verified) {
  const auto session = login_windows_.find(window);
  if (session == login_windows_.end()) return;
  auto& login = session->second;
  if (!login.card_fill_choice || login.offer_revision != revision) return;
  auto* frame = FrameFor(window);
  auto* sender = frame ? BridgeFor(frame) : nullptr;
  if (!verified || !sender) {
    login.card_fill_choice.reset();
    login.cancel_card_verification.RunAndReset();
    if (!sender || !frame->widget()->IsActive()) ClearLogin(window, sender, LoginLifecycle::kClear);
    return;
  }
  login.card_verified = true;
  if (frame->widget()->IsActive()) DeliverVerifiedCard(window, sender);
}

void DesktopHost::DeliverVerifiedCard(const std::string& window, DesktopBridge* sender) {
  const auto session = login_windows_.find(window);
  if (session == login_windows_.end()) return;
  auto& login = session->second;
  if (!login.card_verified || !login.card_fill_choice) return;
  const auto choice = *std::exchange(login.card_fill_choice, std::nullopt);
  login.card_verified = false;
  login.cancel_card_verification.RunAndReset();
  DeliverLogin(sender, choice, /*card_verified=*/true);
}

ohm_status_t DesktopHost::DeliverLogin(DesktopBridge* sender,
                                         const engine::Guid& choice,
                                         bool card_verified) {
  auto& login = login_windows_.at(sender->Window());
  auto* page = EngineBinding::Get().Find(GuidText(login.page));
  if (!page || !LoginFrame(*page, sender) ||
      page->navigation_generation() != login.navigation ||
      !MatchesMainDocument(page->web_contents(), login.frame)) {
    ClearLogin(sender, LoginLifecycle::kClear);
    return OHM_EMPTY;
  }
  struct Delivery {
    raw_ptr<DesktopHost> host;
    raw_ptr<EnginePage> page;
    const engine::ContentFrame& frame;
  } delivery{this, page, login.frame};
  const bool saves_address = login.address_save == choice;
  const bool saves_card = login.card_save == choice;
  const auto status = core_->ChooseLogin(
      login.handle, LoginContext(page->id(), login.frame, true), choice, &delivery,
      [](void* context, const uint8_t* form, size_t form_size, int32_t reading,
         int32_t user_index, const uint8_t* user, size_t user_size,
         int32_t secret_index, const uint8_t* secret, size_t secret_size,
         const int32_t* generated_fields, size_t generated_count,
         const uint8_t* id, const uint8_t* owner, int64_t revision,
         int32_t fills_code) -> ohm_status_t {
        auto& target = *static_cast<Delivery*>(context);
        base::ListValue arguments;
        arguments.Append(std::string_view(reinterpret_cast<const char*>(form), form_size));
        arguments.Append(reading);
        arguments.Append(user_index < 0 ? base::Value() : base::Value(user_index));
        arguments.Append(user_size ? std::string_view(reinterpret_cast<const char*>(user), user_size)
                                   : std::string_view());
        arguments.Append(secret_index);
        arguments.Append(secret_size ? std::string_view(reinterpret_cast<const char*>(secret), secret_size)
                                     : std::string_view());
        base::ListValue generated;
        if (generated_count) {
          for (int32_t index : UNSAFE_BUFFERS(base::span(generated_fields, generated_count))) {
            generated.Append(index);
          }
        }
        arguments.Append(std::move(generated));
        arguments.Append(fills_code != 0);
        std::optional<LoginFillRevision> fill_revision;
        if (id && owner && revision > 0) {
          fill_revision = LoginFillRevision{.id = {}, .owner = {}, .revision = revision};
          base::span(fill_revision->id).copy_from(UNSAFE_BUFFERS(base::span(id, 16u)));
          base::span(fill_revision->owner).copy_from(UNSAFE_BUFFERS(base::span(owner, 16u)));
        }
        const bool accepted = target.host->EvaluateLogin(
            *target.page, target.frame,
            "return globalThis.__ohmCredentialBridge?.fillVisibleLogin(..." +
                JsonArgument(base::Value(std::move(arguments))) + ") ?? false;",
            std::nullopt, fill_revision);
        if (accepted) {
          FilledLoginDocument::CreateForCurrentDocument(
              target.page->web_contents()->GetPrimaryMainFrame());
        }
        return accepted ? OHM_OK : OHM_INVALID_STATE;
      },
      [](void* context, const uint8_t* form, size_t form_size, int32_t reading,
         int32_t focused, const uint8_t* plan, size_t plan_size) -> ohm_status_t {
        auto& target = *static_cast<Delivery*>(context);
        const std::string_view form_id(reinterpret_cast<const char*>(form), form_size);
        const std::string_view values(reinterpret_cast<const char*>(plan), plan_size);
        const bool accepted = target.host->EvaluateLogin(
            *target.page, target.frame,
            "return globalThis.__ohmCredentialBridge?.fillVisibleAddress(" +
                JsonArgument(base::Value(form_id)) + "," + base::NumberToString(reading) + "," +
                base::NumberToString(focused) + "," + std::string(values) + ") ?? false;",
            std::nullopt);
        if (accepted) {
          FilledLoginDocument::CreateForCurrentDocument(
              target.page->web_contents()->GetPrimaryMainFrame());
        }
        return accepted ? OHM_OK : OHM_INVALID_STATE;
      }, card_verified);
  login.validating_save = false;
  if (status != OHM_OK) {
    if (saves_address) sender->Notice("Ohm couldn’t save this.", "confirmation");
    if (saves_card) sender->Notice("Ohm couldn’t save that card.", "confirmation");
    if (card_verified) sender->Notice("Ohm couldn’t fill that card. Select it again.", "confirmation");
    ClearLogin(sender, LoginLifecycle::kClear);
    return status;
  }
  PresentLogin(sender, *page, login.frame, core_->ReportLogin(
      login.handle, LoginContext(page->id(), login.frame, false), {}));
  if (saves_address) sender->Notice("Address saved", "confirmation");
  if (saves_card) sender->Notice("Card saved", "confirmation");
  return status;
}

bool DesktopHost::EvaluateLogin(EnginePage& page,
                                const engine::ContentFrame& frame,
                                std::string source,
                                std::optional<engine::Guid> save_choice,
                                std::optional<LoginFillRevision> fill_revision) {
  const auto* owner = LoginFrame(page, BridgeShowing(page.web_contents()));
  if (!owner || !MatchesMainDocument(page.web_contents(), frame)) {
    return false;
  }
  const auto evaluation = ParseGuid(NewWindowName());
  if (!evaluation) {
    return false;
  }
  engine::EvaluateContentScript request{.page_id = page.id(),
                                        .evaluation_id = *evaluation,
                                        .source = std::move(source),
                                        .frame_id = frame.id};
  const bool accepted = page.Answer(request);
#if BUILDFLAG(IS_WIN)
  ::SecureZeroMemory(request.source.data(), request.source.size());
#endif
  if (accepted) {
    login_replies_.emplace(
        *evaluation, LoginEvaluation{owner->window(), page.id(), frame,
                                     page.navigation_generation(), save_choice,
                                     fill_revision});
  }
  return accepted;
}

void DesktopHost::SettleLogin(const engine::ContentScriptEvaluated& result) {
  const auto pending = login_replies_.find(result.evaluation_id);
  if (pending == login_replies_.end()) {
    return;
  }
  auto evaluation = std::move(pending->second);
  login_replies_.erase(pending);
  auto* frame = FrameFor(evaluation.window);
  auto* sender = frame ? BridgeFor(frame) : nullptr;
  if (!sender || result.page_id != evaluation.page) {
    return;
  }
  const auto session = login_windows_.find(evaluation.window);
  if (!evaluation.save_choice) {
    auto* page = EngineBinding::Get().Find(GuidText(evaluation.page));
    if (!page || !LoginFrame(*page, sender) ||
        page->navigation_generation() != evaluation.navigation ||
        !MatchesMainDocument(page->web_contents(), evaluation.frame)) {
      return;
    }
    if (result.json == "true") {
      if (evaluation.fill_revision && session != login_windows_.end()) {
        core_->ConfirmLoginFill(session->second.handle,
                                LoginContext(evaluation.page, evaluation.frame, false),
                                *evaluation.fill_revision);
      }
    } else {
      sender->Notice("The form changed before Ohm could fill it.", "confirmation");
    }
    return;
  }
  if (session == login_windows_.end() || !session->second.validating_save) {
    return;
  }
  const auto& current = session->second;
  if (current.page != evaluation.page || current.frame.id != evaluation.frame.id ||
      current.navigation != evaluation.navigation || result.json != "true") {
    ClearLogin(sender, LoginLifecycle::kClear);
    return;
  }
  if (DeliverLogin(sender, *evaluation.save_choice) != OHM_OK) {
    sender->Notice("Ohm couldn’t save this password to this Space.", "confirmation");
  }
}

std::string DesktopHost::EmbedPage(DesktopBridge* sender, const std::string& page) {
  EnginePage* engine_page = EngineBinding::Get().Find(base::ToUpperASCII(page));
  content::WebContents* contents = engine_page ? engine_page->web_contents() : nullptr;
  if (!contents) return {};
  // The window that embeds a page last shows it: a page moves from its
  // window's card to a Quick Window and back.
  DesktopBridge* previous = BridgeShowing(contents);
  embedders_[engine_page->key()] = sender;
  if (previous != sender) {
    if (side_panels_.contains(engine_page->key())) {
      if (previous) previous->SidePanelsChanged();
      sender->SidePanelsChanged();
    }
    if (docked_inspectors_.contains(engine_page->key())) {
      const auto changed = engine::Encode(engine::InspectorLayoutChanged{.page_id = engine_page->id()});
      if (previous) previous->Presentation(changed);
      sender->Presentation(changed);
    }
  }
  // A page adopted from a Quick Window may first become eligible here.
  if (LoginDevelopmentEnabled()) {
    InstallLogin(*engine_page, FrameFor(sender->Window()));
  }
  DesktopPeekSource::CreateForWebContents(contents);
  DesktopPictureInPicture::CreateForWebContents(contents);
  content::SetOhmSurfaceHistorySwipe(
      contents, base::BindRepeating([](content::WebContents* source,
                                      float progress, bool complete) {
        auto* bridge = DesktopHost::Get().BridgeShowing(source);
        auto* page = EngineBinding::Get().PageFor(source);
        if (bridge && page) {
          bridge->HistorySwipe(page->key(), progress, complete);
        }
      }));
  content::SetOhmSurfaceWheelZoom(
      contents, base::BindRepeating([](content::WebContents* source, bool zoom_in) {
        auto* bridge = DesktopHost::Get().BridgeShowing(source);
        auto* page = EngineBinding::Get().PageFor(source);
        if (bridge && page) {
          bridge->RunPageZoomStep(page->key(), zoom_in);
        }
      }));
  auto* handle = surface_embed::SurfaceEmbedHandle::FromWebContents(contents);
  if (!handle) {
    surface_embed::SurfaceEmbedHandle::CreateForWebContents(contents);
    handle = surface_embed::SurfaceEmbedHandle::FromWebContents(contents);
  }
  return handle->id().ToString();
}

void DesktopHost::ShowUnavailable(UnavailableFeature feature, content::WebContents* contents) {
  DesktopBridge* bridge = BridgeShowing(contents);
  if (!bridge) {
    DesktopFrame* frame = FrameInUse();
    bridge = frame ? BridgeFor(frame) : nullptr;
  }
  if (bridge) bridge->Unavailable(static_cast<int>(feature));
}

void DesktopHost::ShowNotice(const std::string& message, const std::string& kind) {
  DesktopFrame* frame = FrameInUse();
  if (DesktopBridge* bridge = frame ? BridgeFor(frame) : nullptr) bridge->Notice(message, kind);
}

// static
void OHM_CALL DesktopHost::Wake(void* context) {
  static_cast<DesktopHost*>(context)->DrainSoon();
}

void DesktopHost::DrainSoon() {
  if (drain_posted_.exchange(true)) return;
  content::GetUIThreadTaskRunner({})->PostTask(
      FROM_HERE, base::BindOnce(&DesktopHost::Drain, base::Unretained(this)));
}

void DesktopHost::Drain() {
  drain_posted_ = false;
  if (!app_) return;
  CoreReply batch = core_->Drain(app_);
  if (batch.status == OHM_OK) Publish(batch, nullptr);
  core_->EndTurn(app_);
}

// static
void OHM_CALL DesktopHost::Present(void* ui, const uint8_t* presentation, size_t length) {
  auto* host = static_cast<DesktopHost*>(ui);
  engine::WireReader reader(presentation, length);
  static const size_t kPeek = engine::EnginePresentation(engine::PeekRequested{}).index();
  static const size_t kSidePanel = engine::EnginePresentation(engine::SidePanelRequested{}).index();
  static const size_t kWebNotification = engine::EnginePresentation(engine::WebNotificationPosted{}).index();
  const auto tag = reader.ReadTag();
  if (tag == kWebNotification) {
    engine::WebNotificationPosted notification;
    if (engine::Read(reader, notification)) {
      host->PresentWebNotification(notification, {presentation, presentation + length});
      return;
    }
  }
  if (tag == kSidePanel) {
    engine::SidePanelRequested panel;
    if (engine::Read(reader, panel)) host->PresentForPage(panel.page_id, panel);
    return;
  }
  if (tag == kPeek) {
    engine::PeekRequested peek;
    if (engine::Read(reader, peek)) {
      host->PresentPeek(peek, {presentation, presentation + length});
      return;
    }
  }
  if (!reader.ok() || tag >= std::variant_size_v<engine::EnginePresentation>) {
    return;
  }
  const bool content_event = IsPresentation<engine::ContentMessagePosted,
                                            engine::ContentScriptEvaluated,
                                            engine::PageScriptEvaluated>(tag);
  const bool login_enabled = host->LoginDevelopmentEnabled();
  const bool login_lifecycle = login_enabled &&
      IsPresentation<engine::PageViewReady, engine::PageNavigationStarted,
                     engine::PageRendererGone, engine::PagePasswordControlChanged>(tag);
  const bool page_output = IsPresentation<engine::PageCaptured, engine::PageExported>(tag);
  const bool inspector_event = IsPresentation<engine::InspectorLayoutChanged, engine::InspectorClosed>(tag);
  if (!content_event && !login_lifecycle && !page_output && !inspector_event) {
    const std::vector<uint8_t> bytes(presentation, presentation + length);
    for (DesktopBridge* bridge : host->bridges_) {
      bridge->Presentation(bytes);
    }
    return;
  }
  auto message = engine::Decode<engine::EnginePresentation>(presentation, length);
  if (!message || (login_enabled && std::holds_alternative<engine::PageScriptEvaluated>(*message))) {
    return;
  }
  if (page_output) {
    const std::vector<uint8_t> bytes(presentation, presentation + length);
    std::visit(absl::Overload{
        [&](const engine::PageCaptured& result) {
          host->PresentPageOutput(result.page_id, result.capture_id, bytes,
                                  engine::PageCaptured{.page_id = result.page_id,
                                                        .capture_id = result.capture_id});
        },
        [&](const engine::PageExported& result) {
          host->PresentPageOutput(result.page_id, result.export_id, bytes,
                                  engine::PageExported{.page_id = result.page_id,
                                                        .export_id = result.export_id,
                                                        .failure = engine::PageExportFailure::kFailed});
        },
        [](const auto&) {},
    }, *message);
    return;
  }
  if (const auto* result = std::get_if<engine::ContentScriptEvaluated>(&*message);
      login_enabled && result) {
    host->SettleLogin(*result);
    return;
  }
  if (auto* content = std::get_if<engine::ContentMessagePosted>(&*message)) {
    if (content->handler == kLoginHandler) {
      host->ReceiveLoginReport(*content);
#if BUILDFLAG(IS_WIN)
      ::SecureZeroMemory(content->body.data(), content->body.size());
#endif
      return;
    }
    if (login_enabled && content->handler != kCosmeticHandler && content->handler != kFirstPaintHandler) {
      return;
    }
    if (content->handler == kCosmeticHandler && content->frame.is_main_frame) {
      host->picker_documents_[GuidText(content->page_id)] = content->frame.id;
    }
  }
  if (const auto* ready = std::get_if<engine::PageViewReady>(&*message)) {
    if (auto* page = EngineBinding::Get().Find(GuidText(ready->page_id))) {
      auto* frame = host->FrameShowing(page->web_contents());
      host->InstallLogin(*page, frame ? frame : host->FrameFor(page->window()));
    }
  }
  if (const auto* navigation = std::get_if<engine::PageNavigationStarted>(&*message)) {
    host->UpdateLoginPage(navigation->page_id, LoginLifecycle::kNavigation);
  }
  if (const auto* gone = std::get_if<engine::PageRendererGone>(&*message)) {
    host->UpdateLoginPage(gone->page_id, LoginLifecycle::kClear);
  }
  if (const auto* extension = std::get_if<engine::PagePasswordControlChanged>(&*message);
      extension && extension->extension_controls_passwords) {
    host->UpdateLoginPage(extension->page_id, LoginLifecycle::kClear);
  }
  if (const auto* layout = std::get_if<engine::InspectorLayoutChanged>(&*message)) {
    host->PresentForPage(layout->page_id, *layout);
    return;
  }
  if (const auto* closing = std::get_if<engine::InspectorClosed>(&*message)) {
    host->PresentForPage(closing->page_id, *closing);
    return;
  }
  const std::vector<uint8_t> bytes(presentation, presentation + length);
  for (DesktopBridge* bridge : host->bridges_) bridge->Presentation(bytes);
}

void DesktopHost::PresentWebNotification(const engine::WebNotificationPosted& posted,
                                         const std::vector<uint8_t>& bytes) {
  auto& binding = EngineBinding::Get();
  EnginePage* page = binding.Find(GuidText(posted.page_id));
  if (page) {
    if (auto* bridge = BridgeShowing(page->web_contents()); bridge && bridge->IsJavascriptAllowed()) {
      bridge->Presentation(bytes);
      return;
    }
    auto* owner = FrameFor(page->window());
    if (auto* bridge = owner ? BridgeFor(owner) : nullptr; bridge && bridge->IsJavascriptAllowed()) {
      bridge->Presentation(bytes);
      return;
    }
  }
  binding.Notifications().Answer(engine::AnswerWebNotification{
      .page_id = posted.page_id,
      .notification_id = posted.notification_id,
      .answer = engine::WebNotificationAnswer::kDeclined});
}

void DesktopHost::PresentPeek(const engine::PeekRequested& peek, std::vector<uint8_t> bytes) {
  EnginePage* page = EngineBinding::Get().Find(GuidText(peek.page_id));
  auto* contents = page ? page->web_contents() : nullptr;
  if (!contents) return;
  auto reply = base::BindOnce(
      [](DesktopHost* host, base::WeakPtr<content::WebContents> page, std::vector<uint8_t> bytes,
         std::optional<gfx::RectF> bounds) {
        if (page) {
          if (auto* bridge = host->BridgeShowing(page.get())) bridge->Presentation(bytes, bounds);
        }
      }, base::Unretained(this), contents->GetWeakPtr(), std::move(bytes));
  if (auto* source = DesktopPeekSource::FromWebContents(contents)) {
    source->Read(peek.url, std::move(reply));
  } else {
    std::move(reply).Run(std::nullopt);
  }
}

bool DesktopHost::PresentForPage(
    const engine::Guid& page_id,
    const engine::EnginePresentation& presentation) {
  EnginePage* page = EngineBinding::Get().Find(GuidText(page_id));
  if (!page) {
    return false;
  }
  DesktopFrame* frame = FrameShowing(page->web_contents());
  if (!frame) {
    frame = FrameFor(page->window());
  }
  if (!frame || frame->finishing()) {
    return false;
  }
  DesktopBridge* bridge = BridgeFor(frame);
  auto* contents = frame->interface_contents();
  auto* main = contents ? contents->GetPrimaryMainFrame() : nullptr;
  if (!bridge || !bridge->IsJavascriptAllowed() || !main ||
      !main->IsRenderFrameLive()) {
    return false;
  }
  bridge->Presentation(engine::Encode(presentation));
  return true;
}

void DesktopHost::Publish(const CoreReply& batch, DesktopBridge* except) {
  for (DesktopBridge* bridge : bridges_) {
    if (bridge != except) bridge->Changes(batch);
  }
  for (const auto& [window, login] : login_windows_) {
    if (!login.handle || login.page == engine::Guid{}) {
      continue;
    }
    auto* frame = FrameFor(window);
    auto* bridge = frame ? BridgeFor(frame) : nullptr;
    auto* page = EngineBinding::Get().Find(GuidText(login.page));
    if (!page || !LoginFrame(*page, bridge, /*require_active=*/!login.card_fill_choice)) {
      ClearLogin(window, bridge, LoginLifecycle::kClear);
    } else if (page->navigation_generation() == login.navigation) {
      PresentLogin(bridge, *page, login.frame, core_->ReportLogin(
          login.handle, LoginContext(login.page, login.frame, false), {}));
    }
  }
}

std::optional<EngineBinding::WindowPlacement> DesktopHost::ReserveWindow(const std::string& profile,
                                                                         bool own_window) {
  // The Space holding the profile, as `frame`'s interface last said: a Browser
  // placed in a Space opens its page's popups as Quick Windows there.
  const auto space_in = [this, &profile](const DesktopFrame* frame) -> std::optional<std::string> {
    DesktopBridge* bridge = frame ? BridgeFor(frame) : nullptr;
    return bridge ? bridge->SpaceFor(profile) : std::nullopt;
  };
  // An off-the-record profile is private browsing's, whose Browsers belong to
  // the private window while one of its Spaces holds that profile, and to no
  // window once it has closed.
  if (Profile* engine_profile = EngineBinding::Get().Profiles().Find(profile);
      engine_profile && engine_profile->IsOffTheRecord()) {
    DesktopFrame* frame = PrivateFrame();
    const std::optional<std::string> space = space_in(frame);
    if (!space) return std::nullopt;
    return EngineBinding::WindowPlacement{frame->window(), *space};
  }
  // Ohm is one window: an engine Browser joins the browser window in use,
  // in the Space that holds its profile; every browser window shows the same
  // Spaces. Before any interface has said, the core decides the Space when
  // its first tab is offered.
  DesktopFrame* in_use = BrowsingFrameInUse();
  const std::string space = space_in(in_use).value_or(std::string());
  DesktopFrame* frame = own_window ? OpenWindow() : in_use;
  if (!frame) return std::nullopt;
  return EngineBinding::WindowPlacement{frame->window(), space};
}

// The window reserved for an engine Browser comes forward for its first tab.
// Nothing embeds that tab yet, so the reservation alone names the window.
void DesktopHost::PresentWindow(const EngineBinding::WindowPlacement& placement, bool focused) {
  if (DesktopFrame* frame = FrameFor(placement.window); frame && focused) frame->widget()->Activate();
}

// Drop shell-owned state and any side-panel document before the page's
// contents leave their Browser.
void DesktopHost::ReleasePage(const std::string& page) {
  if (auto id = ParseGuid(page)) {
    UpdateLoginPage(*id, LoginLifecycle::kClear);
    std::erase_if(pending_page_outputs_, [&id](const auto& entry) {
      return entry.second.page == *id;
    });
  }
  login_pages_.erase(page);
  DismissSidePanel(page);
  DockInspector(page, nullptr);
  embedders_.erase(page);
  picker_documents_.erase(page);
}

// A docked frontend keeps its engine ownership. The showing interface
// receives a handle to embed its surface, as it does for the inspected page.
void DesktopHost::DockInspector(const std::string& page, content::WebContents* frontend) {
  if (auto previous = docked_inspectors_.find(page); previous != docked_inspectors_.end()) {
    if (previous->second) {
      if (auto* connector = previous->second->GetSurfaceEmbedConnector()) {
        // Undocking hands the frontend back to Views synchronously.
        connector->GetDelegate()->DetachedByHost();
      }
    }
    docked_inspectors_.erase(previous);
  }
  if (frontend) {
    docked_inspectors_.emplace(page, frontend->GetWeakPtr());
  }
}

std::string DesktopHost::InspectorSurface(DesktopBridge* sender, const std::string& page_id) {
  auto* page = PageOwnedBy(sender, page_id);
  if (!page || !CanOpenInspector(sender, *page->web_contents())) return {};
  const auto found = docked_inspectors_.find(page->key());
  if (found == docked_inspectors_.end() || !found->second) return {};
  return surface_embed::SurfaceEmbedHandle::CreateForWebContents(found->second.get())->id().ToString();
}

void DesktopHost::ReleaseProfile(const std::string& profile) {}

base::Value DesktopHost::SidePanelForPage(DesktopBridge* sender, const std::string& page_id) {
  auto* page = PageOwnedBy(sender, page_id);
  if (!page) return base::Value();
  const auto panel = side_panels_.find(page->key());
  return panel == side_panels_.end() || panel->second->is_dismissing()
             ? base::Value()
             : panel->second->Describe(page->key());
}

bool DesktopHost::OpenSidePanel(DesktopBridge* sender,
                                const std::string& page_id,
                                const std::string& extension_id) {
  auto* page = PageOwnedBy(sender, page_id);
  auto* frame = FrameFor(sender->Window());
  if (!page || !frame || frame->kind() == WindowKind::kQuick) return false;

  auto* contents = page->web_contents();
  auto* browser = EngineBinding::Get().Browsers().Holding(contents);
  const auto* extension = browser ? EngineExtensions::SidePanelExtension(contents, extension_id) : nullptr;
  if (!extension) return false;
  auto* service = extensions::SidePanelService::Get(browser->GetProfile());
  const GURL url = SidePanel::ResolveURL(*service, *extension, *contents);
  if (!url.is_valid() || url.host() != extension_id) return false;

  const auto existing = side_panels_.find(page->key());
  if (existing != side_panels_.end() && existing->second->Shows(url)) return true;
  auto* tab = browser->tab_strip_model()->GetTabForWebContents(contents);
  if (!tab) return false;
  // Resolve the backing Browser through its tab, which may move to a new window.
  auto host = extensions::ExtensionViewHostFactory::CreateSidePanelHost(*extension, url, nullptr, tab);
  if (!host) return false;
  side_panels_[page->key()] = std::make_unique<SidePanel>(
      contents, *service, std::move(host), extension_id, extension->name(),
      base::BindRepeating(&DesktopHost::DismissSidePanel, base::Unretained(this), page->key()));
  SidePanelChanged(*page);
  return true;
}

void DesktopHost::CloseSidePanel(DesktopBridge* sender,
                                 const std::string& page_id,
                                 const std::string& extension) {
  auto* page = PageOwnedBy(sender, page_id);
  if (!page) return;
  const auto panel = side_panels_.find(page->key());
  if (panel != side_panels_.end() && panel->second->extension() == extension) {
    DismissSidePanel(page->key());
  }
}

void DesktopHost::DismissSidePanel(const std::string& page) {
  if (!side_panels_.erase(page)) return;
  if (auto* owner = EngineBinding::Get().Find(page)) SidePanelChanged(*owner);
}

void DesktopHost::SidePanelChanged(EnginePage& page) {
  auto* bridge = BridgeShowing(page.web_contents());
  if (!bridge) {
    if (auto* frame = FrameFor(page.window())) bridge = BridgeFor(frame);
  }
  if (bridge) bridge->SidePanelsChanged();
}

void DesktopHost::RetractSidePanels(Profile* profile,
                                    const std::string& extension,
                                    std::optional<int> tab) {
  if (!profile) return;
  std::vector<std::string> retracting;
  for (const auto& [key, panel] : side_panels_) {
    if (panel->extension() != extension) continue;
    auto* page = EngineBinding::Get().Find(key);
    auto* contents = page ? page->web_contents() : nullptr;
    if (!contents || Profile::FromBrowserContext(contents->GetBrowserContext())->GetOriginalProfile() !=
                         profile->GetOriginalProfile()) {
      continue;
    }
    if (!tab || sessions::SessionTabHelper::IdForTab(contents).id() == *tab) retracting.push_back(key);
  }
  for (const auto& key : retracting) DismissSidePanel(key);
}

// --- Hooks the binding and Chromium call (ohm_chrome_hooks.h) -------------

namespace {

// The permission requests Ohm is answering now. Chromium can raise the same
// requests again inside the answer; they already have it (see
// AnswerPermissionRequests in ohm_permission_prompt.h).
const permissions::PermissionPrompt::Delegate* g_answering_permission = nullptr;

}  // namespace

bool IsInstalledProduct() {
  // Decided by where chrome.exe is, as Chromium decides its install mode,
  // so no launch waits on the disk to know.
  static const bool installed = [] {
    base::FilePath exe;
    if (!base::PathService::Get(base::FILE_EXE, &exe)) return false;
    const base::FilePath application = exe.DirName();
    return base::FilePath::CompareEqualIgnoreCase(application.BaseName().value(), FILE_PATH_LITERAL("Application")) &&
           base::FilePath::CompareEqualIgnoreCase(application.DirName().BaseName().value(),
                                                  install_static::kProductPathName);
  }();
  return installed;
}

bool IsEnabled() {
  static const bool enabled = IsInstalledProduct() || base::CommandLine::ForCurrentProcess()->HasSwitch(kHostSwitch);
  return enabled;
}

bool OpenFromLaunch(Profile* profile, const base::CommandLine& command_line, const base::FilePath& cur_dir) {
  DesktopHost& host = DesktopHost::Get();
#if BUILDFLAG(IS_WIN)
  auto task = command_line.GetSwitchValueASCII(kJumpTaskSwitch);
  if (IsJumpTask(task)) return host.OpenJumpTask(std::move(task));
#endif
  // Chromium reads the links and documents as it reads its own launches:
  // the argument after --single-argument whole, a path made a file address
  // against the folder the launch ran in. A tab only an unregistered direct
  // launch scheme would bring is no launch of Ohm's.
  std::vector<std::string> urls;
  for (const StartupTab& tab : StartupTabProviderImpl().GetCommandLineTabs(command_line, cur_dir, profile)) {
    if (tab.url.is_valid() && !tab.is_untrusted_launch) urls.push_back(tab.url.spec());
  }
  return host.OpenLaunch(std::move(urls));
}

#if BUILDFLAG(IS_WIN)
namespace {

// These engine URLs belong to Ohm's Space-scoped Passwords settings, as in
// BrowserPage on the Mac. Diagnostic pages likewise stay out of Ohm.
class EngineAutofillPageThrottle final : public content::NavigationThrottle {
 public:
  explicit EngineAutofillPageThrottle(content::NavigationThrottleRegistry& registry)
      : NavigationThrottle(registry) {}

  const char* GetNameForLogging() override { return "OhmEngineAutofillPageThrottle"; }
  ThrottleCheckResult WillStartRequest() override { return CheckDestination(); }
  ThrottleCheckResult WillRedirectRequest() override { return CheckDestination(); }

 private:
  static bool IsManagerPage(const GURL& url) {
    if (url.host() == password_manager::kChromeUIPasswordManagerHost) return true;
    if (url.host() != chrome::kChromeUISettingsHost) return false;
    const auto section = url.path().substr(0, url.path().find('/', 1));
    return section == "/passwords" || section == "/autofill" ||
           section == "/payments" || section == "/addresses" ||
           section == "/contactInfo" || section == "/passkeys" ||
           section == "/enhancedAutofill" || section == "/identityDocs" ||
           section == "/travel" || section == "/shopping";
  }

  ThrottleCheckResult CheckDestination() {
    auto* navigation = navigation_handle();
    const auto& url = navigation->GetURL();
    if (!url.SchemeIs(content::kChromeUIScheme)) return PROCEED;
    if (url.host() == chrome::kChromeUIAutofillInternalsHost ||
        url.host() == chrome::kChromeUIAutofillMlInternalsHost ||
        url.host() == chrome::kChromeUIPasswordManagerInternalsHost) {
      return CANCEL_AND_IGNORE;
    }
    if (!IsManagerPage(url)) return PROCEED;

    if (navigation->IsInPrimaryMainFrame())
      DesktopHost::Get().ReplaceEngineAutofillPage(navigation->GetWebContents());
    // The current document stays in place, like going back from the manager
    // on the Mac, and the engine's manager never commits to the card.
    return CANCEL_AND_IGNORE;
  }
};

}  // namespace
#endif

void AddNavigationThrottle(content::NavigationThrottleRegistry& registry) {
  if (!IsEnabled()) return;
#if BUILDFLAG(IS_WIN)
  registry.AddThrottle(std::make_unique<EngineAutofillPageThrottle>(registry));
#endif
  registry.AddThrottle(EngineBinding::LinkThrottle(registry));
}

// A page the core asked whether it may close answers the core.
bool CompletePageClosePreparation(content::WebContents* contents, bool proceed) {
  return AnswerBeforeUnload(contents, proceed);
}

// A request Ohm's permission record covers is asked through the page, so
// the decision is recorded per Space. Others have no prompt in this build yet
// and Chromium settles them as unanswered.
std::unique_ptr<permissions::PermissionPrompt> CreatePermissionPrompt(
    content::WebContents* contents,
    permissions::PermissionPrompt::Delegate* delegate) {
  if (delegate->ShouldDropCurrentRequestIfCannotShowQuietly()) return nullptr;
  if (g_answering_permission == delegate) return nullptr;
  return EngineBinding::Get().PermissionPrompt(contents, delegate);
}

// Chromium's toasts become a notice in the window in use.
void ShowEngineNotice(const std::u16string& message, ToastId toast) {
  if (!IsEnabled() || !DesktopHost::Get().started() || message.empty()) return;
  DesktopHost::Get().ShowNotice(base::UTF16ToUTF8(message), toast == ToastId::kLinkCopied ? "link" : "confirmation");
}

// Windows has no system translation panel to hand a selection to, as the Mac
// does, and Chromium's partial-translate bubble needs a Views browser frame.
void TranslateSelection(const std::u16string& text) {
  if (!IsEnabled() || !DesktopHost::Get().started() || text.empty()) return;
  DesktopHost::Get().ShowUnavailable(UnavailableFeature::kTranslation);
}

void EnsureOhmUIStarted(Browser* browser) {
  // A review launch names its own engine profile root, so it never opens a
  // Chromium profile another browser on the machine keeps. The installed
  // product keeps Chromium's own folder for Ohm's install mode,
  // %LOCALAPPDATA%\Ohm\User Data, which no other browser uses.
  CHECK(IsInstalledProduct() || base::CommandLine::ForCurrentProcess()->HasSwitch("user-data-dir"));
  DesktopHost::Get().Start(browser);
}

bool CanCreateEngineBrowser(Profile* profile) {
  if (!IsEnabled() || !DesktopHost::Get().started()) return true;
  return EngineBinding::Get().Browsers().MayCreate(profile);
}

void AnswerPermissionRequests(permissions::PermissionPrompt::Delegate& delegate, bool grants, bool remembers) {
  base::AutoReset<const permissions::PermissionPrompt::Delegate*> answering(&g_answering_permission, &delegate);
  if (grants && remembers) {
    delegate.Accept(std::monostate());
  } else if (grants) {
    delegate.AcceptThisTime(std::monostate());
  } else if (remembers) {
    delegate.Deny(std::monostate());
  } else {
    delegate.Dismiss(std::monostate());
  }
}

}  // namespace ohm
