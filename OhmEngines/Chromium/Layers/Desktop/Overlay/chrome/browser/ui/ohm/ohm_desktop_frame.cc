#include "chrome/browser/ui/ohm/ohm_desktop_frame.h"

#include <algorithm>
#include <utility>

#include "base/functional/bind.h"
#include "base/json/json_writer.h"
#include "base/task/single_thread_task_runner.h"
#include "base/timer/timer.h"
#include "build/build_config.h"
#include "chrome/browser/devtools/devtools_window.h"
#include "chrome/browser/lifetime/application_lifetime.h"
#include "chrome/browser/lifetime/browser_shutdown.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/ui/ohm/ohm_desktop_host.h"
#include "chrome/browser/ui/ohm/ohm_desktop_ui.h"
#include "chrome/browser/ui/ohm/ohm_engine_page.h"
#include "components/input/native_web_keyboard_event.h"
#include "content/public/browser/keyboard_event_processing_result.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/web_contents.h"
#include "third_party/blink/public/common/input/web_input_event.h"
#include "third_party/blink/public/mojom/page/draggable_region.mojom.h"
#include "third_party/skia/include/core/SkRegion.h"
#include "ui/aura/window.h"
#include "ui/base/hit_test.h"
#include "ui/base/page_transition_types.h"
#include "ui/display/display.h"
#include "ui/display/screen.h"
#include "ui/events/event.h"
#include "ui/events/event_constants.h"
#include "ui/events/keycodes/keyboard_codes.h"
#include "ui/gfx/draggable_region.h"
#include "ui/views/controls/webview/webview.h"
#include "ui/views/focus/focus_manager.h"
#include "ui/views/widget/widget.h"
#include "ui/views/window/client_view.h"
#include "ui/views/window/frame_view.h"
#include "url/gurl.h"

#if BUILDFLAG(IS_WIN)
#include <windows.h>

#include <dwmapi.h>
#include <shobjidl.h>
#include <wrl/client.h>

#include "base/win/win_util.h"
#include "base/win/windows_version.h"
#include "chrome/install_static/install_util.h"
#include "ui/base/win/shell.h"
#include "ui/native_theme/os_settings_provider.h"
#include "ui/views/widget/desktop_aura/desktop_native_widget_aura.h"
#include "ui/views/widget/desktop_aura/desktop_window_tree_host_win.h"
#include "ui/views/win/hwnd_util.h"
#endif

namespace ohm {

namespace {

// The window a first launch opens, which fits a laptop's work area.
constexpr gfx::Size kInitialSize(1280, 820);
// The smallest window the sidebar and a page still fit.
constexpr gfx::Size kMinimumSize(640, 420);
// The private window, and a Quick Window and the smallest one, as the Mac's
// BrowserMacWindowKind and BrowserQuickWindowLayout size them.
constexpr gfx::Size kPrivateSize(1200, 820);
constexpr gfx::Size kQuickSize(720, 460);
constexpr gfx::Size kQuickMinimumSize(600, 400);
// The band along the window's top edge that resizes it, which the system's
// own border no longer covers once the title bar is the interface's, and how
// far along that edge its corners reach.
constexpr int kTopResizeThickness = 5;
constexpr int kTopResizeCornerWidth = 16;
// How long a window asked to close waits for its interface to tell the core,
// and how long each hold of an interface that asks the person first lasts: it
// holds again while it still asks, so only an interface that stopped
// answering leaves the window to close by itself.
constexpr base::TimeDelta kCloseTimeout = base::Seconds(2);
constexpr base::TimeDelta kCloseHold = base::Minutes(1);
// An interface whose renderer died loads again at once, as Chromium's WebUI
// toolbar recovers its own, but one that died kRestoresAtOnce times in a row,
// each within kRestoreSettle of the last, waits kRestoreRetry first, so an
// interface that cannot start never reloads in a loop.
constexpr int kRestoresAtOnce = 3;
constexpr base::TimeDelta kRestoreSettle = base::Seconds(10);
constexpr base::TimeDelta kRestoreRetry = base::Minutes(1);

// Orders the windows by when each was last the one in use.
uint64_t NextActivation() {
  static uint64_t activations = 0;
  return ++activations;
}

gfx::Rect InitialBounds(WindowKind kind) {
  const gfx::Rect work_area = display::Screen::Get()->GetPrimaryDisplay().work_area();
  gfx::Rect bounds(DesktopFrame::SizeFor(kind));
  bounds.set_width(std::min(bounds.width(), work_area.width()));
  bounds.set_height(std::min(bounds.height(), work_area.height()));
  bounds.set_origin(work_area.CenterPoint() - gfx::Vector2d(bounds.width() / 2, bounds.height() / 2));
  return bounds;
}

// The interface of the window `window` names, of `kind`.
GURL InterfaceURL(const std::string& window, WindowKind kind) {
  return GURL(std::string(kOhmDesktopURL) + "?window=" + window + "&kind=" + WindowKindName(kind));
}

// What the window list, the taskbar and accessibility call a window of
// `kind`, as the Mac titles its windows.
std::u16string TitleFor(WindowKind kind) {
  switch (kind) {
    case WindowKind::kBlank:
    case WindowKind::kBrowser:
      return u"Ohm";
    case WindowKind::kPrivate:
      return u"Private Browsing";
    case WindowKind::kQuick:
      return u"Quick Window";
  }
}

#if BUILDFLAG(IS_WIN)
bool SupportsSnapLayouts() {
  return base::win::GetVersion() >= base::win::Version::WIN11;
}

// Keeps the system's frame, which gives the window its border, shadow,
// rounded corners, snapping and side and bottom resizing, without its title
// bar, as Chromium's own browser window does
// (BrowserDesktopWindowTreeHostWin::GetClientAreaInsets).
class DesktopTreeHost : public views::DesktopWindowTreeHostWin {
 public:
  using DesktopWindowTreeHostWin::DesktopWindowTreeHostWin;

  views::FrameMode GetFrameMode() const override {
    return SupportsSnapLayouts() && ShouldUseNativeFrame() ? views::FrameMode::SYSTEM_DRAWN_NO_CONTROLS
                                                           : DesktopWindowTreeHostWin::GetFrameMode();
  }

  // The system sees HTMAXBUTTON on hover and can show its Snap Layouts.
  // Keep the actual press with Ohm's caption so the default window
  // procedure does not paint a native maximize button over the interface.
  bool PreHandleMSG(UINT message, WPARAM w_param, LPARAM l_param, LRESULT* result) override {
    if (message == TaskbarButtonCreated()) {
      taskbar_ready_ = true;
      UpdateDownloadProgress();
    }

    if ((message == WM_NCLBUTTONDOWN || message == WM_NCLBUTTONDBLCLK) &&
        w_param == HTMAXBUTTON && SupportsSnapLayouts()) {
      maximize_pressed_ = true;
      ::SetCapture(GetHWND());
      *result = 0;
      return true;
    }
    if (message == WM_LBUTTONUP && maximize_pressed_) {
      maximize_pressed_ = false;
      const gfx::Point point(static_cast<short>(LOWORD(l_param)), static_cast<short>(HIWORD(l_param)));
      const bool activates = GetNonClientComponent(point) == HTMAXBUTTON;
      ::ReleaseCapture();
      if (activates)
        ::PostMessage(GetHWND(), WM_SYSCOMMAND, GetWidget()->IsMaximized() ? SC_RESTORE : SC_MAXIMIZE, 0);
      *result = 0;
      return true;
    }
    if (message == WM_CAPTURECHANGED || message == WM_CANCELMODE) maximize_pressed_ = false;
    return DesktopWindowTreeHostWin::PreHandleMSG(message, w_param, l_param, result);
  }

  void SetWindowMaterial(WindowMaterial material, bool dark,
                         base::RepeatingClosure changed) {
    const bool first_request = !material_.has_value();
    material_ = material;
    material_dark_ = dark;
    if (first_request) {
      material_changed_ = std::move(changed);
      material_settings_ = ui::OsSettingsProvider::RegisterOsSettingsChangedCallback(
          base::BindRepeating(&DesktopTreeHost::OnMaterialSettingsChanged,
                              base::Unretained(this)));
    }
    RefreshMaterial();
  }

  bool has_window_material() const { return material_visible_; }

  void OnActiveWindowChanged(bool active) override {
    DesktopWindowTreeHostWin::OnActiveWindowChanged(active);
    RefreshMaterial();
  }

  void HandleDisplayChange() override {
    DesktopWindowTreeHostWin::HandleDisplayChange();
    RefreshMaterial();
  }

  void SetFullscreen(bool fullscreen, int64_t target_display_id) override {
    auto weak = GetWeakPtr();
    DesktopWindowTreeHostWin::SetFullscreen(fullscreen, target_display_id);
    if (weak) RefreshMaterial();
  }

  void SetBackgroundColor(SkColor color) override {
    DesktopWindowTreeHostWin::SetBackgroundColor(color);
    if (material_visible_) ApplyMaterialTone();
  }

  void SetDownloadProgress(bool transferring, std::optional<int> percent) {
    if (progress_applied_ && transferring_ == transferring && progress_ == percent) return;
    transferring_ = transferring;
    progress_ = percent;
    UpdateDownloadProgress();
  }

  bool GetClientAreaInsets(gfx::Insets* insets, int frame_thickness) const override {
    if (!ShouldUseNativeFrame()) return false;
    if (GetWidget()->IsFullscreen()) {
      *insets = gfx::Insets();
      return true;
    }
    // A maximized window extends past the screen by the frame's thickness on
    // every side; any other keeps no non-client area along its top, where
    // Windows would otherwise draw its own title bar.
    const int top = GetWidget()->IsMaximized() ? frame_thickness : 0;
    *insets = gfx::Insets::TLBR(top, frame_thickness, frame_thickness, frame_thickness);
    return true;
  }

  bool GetDwmFrameInsetsInPixels(gfx::Insets* insets) const override {
    *insets = gfx::Insets();
    return true;
  }

 private:
  void OnMaterialSettingsChanged(bool force_notify) { RefreshMaterial(); }

  void ApplyMaterialTone() {
    const BOOL dark = material_dark_;
    ::DwmSetWindowAttribute(GetHWND(), DWMWA_USE_IMMERSIVE_DARK_MODE, &dark, sizeof(dark));
  }

  void RefreshMaterial() {
    if (!material_ || !GetHWND() ||
        base::win::GetVersion() < base::win::Version::WIN11_22H2) {
      return;
    }
    const auto& settings = ui::OsSettingsProvider::Get();
    const bool available = !IsFullscreen() && !base::win::IsCurrentSessionRemote() &&
                           !settings.ForcedColorsActive() && !settings.PrefersReducedTransparency();
    const auto backdrop = !available ? DWMSBT_NONE
                          : *material_ == WindowMaterial::kAcrylic ? DWMSBT_TRANSIENTWINDOW
                                                                 : DWMSBT_MAINWINDOW;
    if (backdrop != DWMSBT_NONE) ApplyMaterialTone();
    if (applied_backdrop_ == backdrop) return;

    const int margin = available ? -1 : 0;
    const MARGINS margins = {margin, margin, margin, margin};
    const bool visible = SUCCEEDED(::DwmSetWindowAttribute(GetHWND(), DWMWA_SYSTEMBACKDROP_TYPE,
                                                          &backdrop, sizeof(backdrop))) &&
                         SUCCEEDED(::DwmExtendFrameIntoClientArea(GetHWND(), &margins)) && available;
    if (available && !visible) {
      const auto none = DWMSBT_NONE;
      const MARGINS opaque = {};
      ::DwmSetWindowAttribute(GetHWND(), DWMWA_SYSTEMBACKDROP_TYPE, &none, sizeof(none));
      ::DwmExtendFrameIntoClientArea(GetHWND(), &opaque);
    }
    applied_backdrop_ = visible ? backdrop : DWMSBT_NONE;
    if (material_visible_ == visible) return;
    material_visible_ = visible;
    material_changed_.Run();
  }

  static UINT TaskbarButtonCreated() {
    static const UINT message = ::RegisterWindowMessage(L"TaskbarButtonCreated");
    return message;
  }

  void UpdateDownloadProgress() {
    progress_retry_.Stop();
    progress_applied_ = taskbar_ready_ && ApplyDownloadProgress();
    // The final idle update may be the last one the interface sends.
    if (taskbar_ready_ && !progress_applied_) {
      progress_retry_.Start(FROM_HERE, base::Seconds(1), this, &DesktopTreeHost::UpdateDownloadProgress);
    }
  }

  bool ApplyDownloadProgress() {
    Microsoft::WRL::ComPtr<ITaskbarList3> taskbar;
    if (FAILED(::CoCreateInstance(CLSID_TaskbarList, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&taskbar))) ||
        FAILED(taskbar->HrInit())) {
      return false;
    }
    if (!transferring_) {
      return SUCCEEDED(taskbar->SetProgressState(GetHWND(), TBPF_NOPROGRESS));
    }
    if (!progress_) {
      return SUCCEEDED(taskbar->SetProgressState(GetHWND(), TBPF_INDETERMINATE));
    }
    return SUCCEEDED(taskbar->SetProgressState(GetHWND(), TBPF_NORMAL)) &&
           SUCCEEDED(taskbar->SetProgressValue(GetHWND(), *progress_, 100));
  }

  std::optional<WindowMaterial> material_;
  std::optional<DWM_SYSTEMBACKDROP_TYPE> applied_backdrop_;
  bool material_dark_ = false;
  bool material_visible_ = false;
  base::RepeatingClosure material_changed_;
  base::CallbackListSubscription material_settings_;
  bool taskbar_ready_ = false;
  bool maximize_pressed_ = false;
  bool transferring_ = false;
  bool progress_applied_ = false;
  std::optional<int> progress_;
  base::OneShotTimer progress_retry_;
};
#endif

}  // namespace

// The client area, all of it the interface. Where the interface marks
// `app-region: drag`, the point is the window's caption, which the system
// moves, snaps and maximizes on a double click. It is never smaller than its
// window's kind allows.
class DesktopClientView : public views::ClientView {
 public:
  DesktopClientView(views::Widget* widget, views::View* contents, gfx::Size minimum_size)
      : ClientView(widget, contents), minimum_size_(minimum_size) {}

  void SetDraggableRegion(SkRegion region) { draggable_region_ = std::move(region); }
  void SetMaximizeButtonBounds(gfx::Rect bounds) { maximize_button_bounds_ = bounds; }
  bool IsDraggable(const gfx::Point& point) const { return draggable_region_.contains(point.x(), point.y()); }

  gfx::Size GetMinimumSize() const override { return minimum_size_; }

  int NonClientHitTest(const gfx::Point& point) override {
#if BUILDFLAG(IS_WIN)
    if (SupportsSnapLayouts() && !GetWidget()->IsFullscreen() && GetWidget()->widget_delegate()->CanMaximize() &&
        maximize_button_bounds_.Contains(point)) {
      return HTMAXBUTTON;
    }
#endif
    if (IsDraggable(point)) return HTCAPTION;
    return ClientView::NonClientHitTest(point);
  }

 private:
  const gfx::Size minimum_size_;
  SkRegion draggable_region_;
  gfx::Rect maximize_button_bounds_;
};

namespace {

// The frame around the client view, which draws nothing: the client view
// fills the window, and the frame answers only for the top resize band.
class DesktopFrameView : public views::FrameView {
 public:
  gfx::Rect GetBoundsForClientView() const override { return GetLocalBounds(); }
  gfx::Size GetMinimumSize() const override { return GetWidget()->client_view()->GetMinimumSize(); }

  int NonClientHitTest(const gfx::Point& point) override {
    if (!GetLocalBounds().Contains(point)) return HTNOWHERE;
    views::Widget* widget = GetWidget();
    if (!widget->IsMaximized() && !widget->IsFullscreen()) {
      const int edge = GetHTComponentForFrame(point, gfx::Insets::TLBR(kTopResizeThickness, 0, 0, 0),
                                              kTopResizeThickness, kTopResizeCornerWidth,
                                              widget->widget_delegate()->CanResize());
      if (edge != HTNOWHERE) return edge;
    }
    return widget->client_view()->NonClientHitTest(point);
  }
};

}  // namespace

// static
gfx::Size DesktopFrame::SizeFor(WindowKind kind) {
  switch (kind) {
    case WindowKind::kBlank:
    case WindowKind::kBrowser:
      return kInitialSize;
    case WindowKind::kPrivate:
      return kPrivateSize;
    case WindowKind::kQuick:
      return kQuickSize;
  }
}

// static
gfx::Size DesktopFrame::MinimumSizeFor(WindowKind kind) {
  return kind == WindowKind::kQuick ? kQuickMinimumSize : kMinimumSize;
}

// A page can leave the frame without another tab in its Browser becoming
// active, for example when the person switches Spaces from the fullscreen sidebar.
class DesktopFrame::FullscreenPageObserver : public content::WebContentsObserver {
 public:
  explicit FullscreenPageObserver(base::WeakPtr<DesktopFrame> frame) : frame_(frame) {}

  void Watch(content::WebContents* contents) { Observe(contents); }

 private:
  void OnVisibilityChanged(content::Visibility visibility) override {
    if (visibility != content::Visibility::HIDDEN) return;
    base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(
            [](base::WeakPtr<DesktopFrame> frame, base::WeakPtr<content::WebContents> page) {
              if (frame && page && frame->fullscreen_contents() == page.get() &&
                  page->GetVisibility() == content::Visibility::HIDDEN) {
                frame->ExitPageFullscreen();
              }
            },
            frame_, web_contents()->GetWeakPtr()));
  }

  const base::WeakPtr<DesktopFrame> frame_;
};

DesktopFrame::DesktopFrame(std::string window,
                           Profile* profile,
                           WindowKind kind,
                           bool launches,
                           std::optional<gfx::Rect> bounds,
                           std::string quick_request)
    : window_(std::move(window)), kind_(kind), launches_(launches), quick_request_(std::move(quick_request)) {
  SetCanResize(true);
  SetCanMaximize(true);
  SetCanMinimize(true);
  SetTitle(TitleFor(kind_));

  widget_ = std::make_unique<views::Widget>();
  widget_->AddObserver(this);
  views::Widget::InitParams params(views::Widget::InitParams::CLIENT_OWNS_WIDGET,
                                   views::Widget::InitParams::TYPE_WINDOW);
  params.name = "OhmWindow";
  params.delegate = this;
  params.bounds = bounds.value_or(InitialBounds(kind_));
#if BUILDFLAG(IS_WIN)
  auto* native_widget = new views::DesktopNativeWidgetAura(widget_.get());
  params.native_widget = native_widget;
  params.desktop_window_tree_host = new DesktopTreeHost(widget_.get(), native_widget);
#endif
  widget_->Init(std::move(params));
  InterceptClose();
  // Windows reports Alt pressed and let go on its own as the menu key
  // (HWNDMessageHandler::OnSysCommand), which opens the interface's app
  // menu; Alt with another key never reaches it.
  widget_->GetFocusManager()->RegisterAccelerator(ui::Accelerator(ui::VKEY_MENU, ui::EF_NONE),
                                                  ui::AcceleratorManager::kNormalPriority, this);
#if BUILDFLAG(IS_WIN)
  // The installed Ohm's windows are its own on the taskbar: they group and
  // pin with its Start menu shortcut, which Setup gives the app user model
  // ID of Ohm's install mode.
  if (IsInstalledProduct()) {
    ui::win::SetAppIdForWindow(install_static::GetBaseAppId(), views::HWNDForWidget(widget_.get()));
  }
#endif

  // The interface goes into the client view the widget made, never in place
  // of it: the widget keeps the non-client view it built around that view.
  auto web_view = std::make_unique<views::WebView>(profile);
  content::WebContents* contents = web_view->GetWebContents();
  contents->SetDelegate(this);
  contents->SetSupportsDraggableRegions(true);
#if BUILDFLAG(IS_WIN)
  // The interface supplies an opaque canvas until the frame reports a backdrop.
  // Only this document can show through to DWM; embedded pages keep their own base.
  contents->SetPageBaseBackgroundColor(SK_ColorTRANSPARENT);
#endif
  Observe(contents);
  web_view->LoadInitialURL(InterfaceURL(window_, kind_));
  web_view_ = widget_->SetClientContentsView(std::move(web_view));
  widget_->GetNativeWindow()->AddPreTargetHandler(this);
}

bool DesktopFrame::BeginLinkPull(EnginePage& page, const GURL& url,
                                 const gfx::Point& screen_point) {
  if (!active_ || !pulls_links_ || !link_press_ || link_pull_ ||
      kind_ == WindowKind::kQuick || finishing_) return false;
  auto press = std::exchange(link_press_, std::nullopt);
  if ((press->flags & (ui::EF_CONTROL_DOWN | ui::EF_COMMAND_DOWN)) ||
      *pulls_links_ == !!(press->flags & ui::EF_ALT_DOWN)) return false;
  const auto origin = web_view_->GetBoundsInScreen().origin();
  auto* contents = page.web_contents();
  const gfx::Point pressed = origin + (press->origin - gfx::Point());
  if (!contents || !contents->GetContainerBounds().Contains(pressed)) return false;
  link_pull_.emplace(contents->GetWeakPtr(), page.key(), url.spec(), press->origin,
                     base::TimeTicks::Now(), page.navigation_generation());
  ReportLinkPull(gfx::Point() + (screen_point - origin), false, false, true);
  return true;
}

void DesktopFrame::ReportLinkPull(const gfx::Point& point, bool released,
                                  bool cancelled, bool began) {
  if (!link_pull_) return;
  const auto& pull = *link_pull_;
  auto& host = DesktopHost::Get();
  auto* contents = pull.contents.get();
  auto* page = contents ? EngineBinding::Get().PageFor(contents) : nullptr;
  cancelled = cancelled || !page || page->navigation_generation() != pull.navigation ||
              host.FrameShowing(contents) != this;
  host.ShowLinkPull(this, base::DictValue()
      .Set("pageId", pull.page)
      .Set("url", pull.url)
      .Set("originX", pull.origin.x())
      .Set("originY", pull.origin.y())
      .Set("x", point.x())
      .Set("y", point.y())
      .Set("time", (base::TimeTicks::Now() - pull.started).InMillisecondsF())
      .Set("began", began)
      .Set("released", released)
      .Set("cancelled", cancelled));
  if (released || cancelled) link_pull_.reset();
}

void DesktopFrame::CancelLinkPull() {
  link_press_.reset();
  if (!link_pull_) return;
  ReportLinkPull(link_pull_->origin, false, true);
  link_pull_.reset();
}

void DesktopFrame::OnMouseEvent(ui::MouseEvent* event) {
  if (event->type() == ui::EventType::kMouseCaptureChanged) {
    CancelLinkPull();
    return;
  }
  auto* target = static_cast<aura::Window*>(event->target());
  if (!target) return;
  gfx::Point point(event->location());
  const auto window_bounds = web_view_->GetBoundsInScreen();
  const auto target_origin = target->GetBoundsInScreen().origin();
  point.Offset(target_origin.x() - window_bounds.x(), target_origin.y() - window_bounds.y());
  if (event->type() == ui::EventType::kMousePressed) {
    CancelLinkPull();
    if (event->changed_button_flags() == ui::EF_LEFT_MOUSE_BUTTON)
      link_press_.emplace(point, event->flags());
  }
  if (event->type() == ui::EventType::kMouseReleased &&
      (event->changed_button_flags() & ui::EF_LEFT_MOUSE_BUTTON)) {
    link_press_.reset();
    ReportLinkPull(point, true, !gfx::Rect(window_bounds.size()).Contains(point));
  }
  if (event->type() == ui::EventType::kMouseDragged && event->IsLeftMouseButton()) {
    ReportLinkPull(point, false, false);
  }
  if (event->type() == ui::EventType::kMouseMoved && !event->IsLeftMouseButton()) {
    CancelLinkPull();
  }
}

void DesktopFrame::OnKeyEvent(ui::KeyEvent* event) {
  if (link_pull_ && event->type() == ui::EventType::kKeyPressed && event->key_code() == ui::VKEY_ESCAPE) {
    CancelLinkPull();
    event->SetHandled();
  }
}

void DesktopFrame::ReturnFocus() {
#if BUILDFLAG(IS_WIN)
  // The app may have closed its window meanwhile, or another may have taken
  // its handle; only a window still on screen takes the focus.
  if (return_window_ != gfx::kNullAcceleratedWidget && ::IsWindow(return_window_) &&
      ::IsWindowVisible(return_window_)) {
    ::SetForegroundWindow(return_window_);
  }
#endif
  return_window_ = gfx::kNullAcceleratedWidget;
}

DesktopFrame::~DesktopFrame() {
  if (!widget_) return;
  if (auto* window = widget_->GetNativeWindow()) window->RemovePreTargetHandler(this);
  widget_->RemoveObserver(this);
  if (views::FocusManager* focus_manager = widget_->GetFocusManager()) focus_manager->UnregisterAccelerators(this);
}

content::WebContents* DesktopFrame::interface_contents() const {
  return web_view_ ? web_view_->GetWebContents() : nullptr;
}

base::DictValue DesktopFrame::State() const {
  base::DictValue state;
  state.Set("maximized", widget_->IsMaximized());
  state.Set("fullscreen", widget_->IsFullscreen());
  state.Set("active", active_);
#if BUILDFLAG(IS_WIN)
  const auto* native = static_cast<DesktopTreeHost*>(widget_->GetNativeWindow()->GetHost());
  state.Set("hasWindowMaterial", native->has_window_material());
#endif
  if (fullscreen_contents_) {
    state.Set("fullscreenPageId", fullscreen_page_);
    if (fullscreen_origin_) state.Set("fullscreenOrigin", *fullscreen_origin_);
  }
  return state;
}

void DesktopFrame::BeginPageFullscreen(const Browser* browser, content::WebContents* contents,
                                      std::string page) {
  fullscreen_browser_ = browser;
  fullscreen_contents_ = contents->GetWeakPtr();
  fullscreen_page_ = std::move(page);
  if (!fullscreen_observer_) {
    fullscreen_observer_ = std::make_unique<FullscreenPageObserver>(weak_factory_.GetWeakPtr());
  }
  fullscreen_observer_->Watch(contents);
  ReportState();
}

void DesktopFrame::EndPageFullscreen() {
  if (fullscreen_observer_) fullscreen_observer_->Watch(nullptr);
  fullscreen_browser_ = nullptr;
  fullscreen_contents_.reset();
  fullscreen_page_.clear();
  fullscreen_origin_.reset();
  ReportState();
}

void DesktopFrame::SetFullscreenDisclosure(std::optional<std::string> origin) {
  fullscreen_origin_ = std::move(origin);
  ReportState();
}

bool DesktopFrame::ExitPageFullscreen() {
  if (!fullscreen_contents_) return false;
  fullscreen_contents_->ExitFullscreen(/*will_cause_resize=*/false);
  return true;
}

void DesktopFrame::Adopt(std::string window) {
  window_ = std::move(window);
  launches_ = false;
}

void DesktopFrame::SetMaximizeButtonBounds(gfx::Rect bounds) {
  if (client_view_) client_view_->SetMaximizeButtonBounds(bounds);
}

void DesktopFrame::SetWindowMaterial(WindowMaterial material, bool dark) {
#if BUILDFLAG(IS_WIN)
  auto* native = static_cast<DesktopTreeHost*>(widget_->GetNativeWindow()->GetHost());
  native->SetWindowMaterial(material, dark,
      base::BindRepeating(&DesktopFrame::ReportState, weak_factory_.GetWeakPtr()));
#endif
}

void DesktopFrame::SetDownloadProgress(bool transferring, std::optional<int> progress) {
#if BUILDFLAG(IS_WIN)
  auto* native = static_cast<DesktopTreeHost*>(widget_->GetNativeWindow()->GetHost());
  native->SetDownloadProgress(transferring, progress);
#endif
}

void DesktopFrame::Show(bool activates) {
  if (!activates) {
    widget_->ShowInactive();
    return;
  }
  widget_->Show();
  web_view_->RequestFocus();
}

void DesktopFrame::InterceptClose() {
  widget_->MakeCloseSynchronous(base::BindOnce(&DesktopFrame::CloseRequested, base::Unretained(this)));
}

void DesktopFrame::CloseRequested(views::Widget::ClosedReason reason) {
  // The widget takes the callback once per request.
  InterceptClose();
  if (finishing_ || close_timeout_.IsRunning()) return;
  if (!DesktopHost::Get().RequestClose(this)) {
    Finish();
    return;
  }
  close_timeout_.Start(FROM_HERE, kCloseTimeout, base::BindOnce(&DesktopFrame::Finish, base::Unretained(this)));
}

void DesktopFrame::HoldClose() {
  if (finishing_ || !close_timeout_.IsRunning()) return;
  close_timeout_.Start(FROM_HERE, kCloseHold, base::BindOnce(&DesktopFrame::Finish, base::Unretained(this)));
}

void DesktopFrame::CancelClose() {
  close_timeout_.Stop();
}

void DesktopFrame::Finish() {
  if (finishing_) return;
  finishing_ = true;
  close_timeout_.Stop();
  widget_->Hide();
  // The host lets the frame go, and its widget with it, once this turn is
  // done with them. The last window closing ends the browser, as Ohm is its
  // windows.
  base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE, base::BindOnce(
                     [](base::WeakPtr<DesktopFrame> frame) {
                       if (!frame) return;
                       DesktopHost& host = DesktopHost::Get();
                       host.FrameClosed(frame.get());
                       if (host.FrameInUse()) return;
                       host.CloseCore();
                       chrome::AttemptExit();
                     },
                     weak_factory_.GetWeakPtr()));
}

views::ClientView* DesktopFrame::CreateClientView(views::Widget* widget) {
  client_view_ = new DesktopClientView(widget, TransferOwnershipOfContentsView(), MinimumSizeFor(kind_));
  return client_view_;
}

std::unique_ptr<views::FrameView> DesktopFrame::CreateFrameView(views::Widget* widget) {
  return std::make_unique<DesktopFrameView>();
}

// A press where the interface marks `app-region: drag` stays with the frame,
// which leaves it to the system to move, snap or maximize the window. Sent
// into the interface's native view, the press would be taken there and the
// window would never move; BrowserView keeps a web app's draggable region
// from its contents the same way.
bool DesktopFrame::ShouldDescendIntoChildForEventHandling(gfx::NativeView child, const gfx::Point& location) {
  if (!client_view_) return true;
  gfx::Point point = location;
  views::View::ConvertPointToTarget(widget_->GetRootView(), client_view_, &point);
  return !client_view_->IsDraggable(point);
}

// Only a close that skips the request, such as the system ending the
// session, closes the widget itself.
void DesktopFrame::OnWidgetClosing(views::Widget* widget) {
  CancelLinkPull();
  Finish();
}

// The widget can still answer that it is active while it hears it is not, so
// the window's state follows what it hears.
void DesktopFrame::OnWidgetActivationChanged(views::Widget* widget, bool active) {
  if (!active) CancelLinkPull();
  active_ = active;
  if (active) activation_ = NextActivation();
  ReportState();
}

void DesktopFrame::OnWidgetBoundsChanged(views::Widget* widget, const gfx::Rect& new_bounds) {
  ReportState();
}

bool DesktopFrame::AcceleratorPressed(const ui::Accelerator& accelerator) {
  if (accelerator.key_code() != ui::VKEY_MENU) return false;
  DesktopHost::Get().ShowAppMenu(this);
  return true;
}

bool DesktopFrame::CanHandleAccelerators() const {
  return !finishing_ && widget_ && widget_->IsVisible();
}

void DesktopFrame::ReportState() {
  const base::DictValue state = State();
  std::string serialized = base::WriteJson(state).value_or(std::string());
  if (serialized == reported_state_) return;
  reported_state_ = std::move(serialized);
  DesktopHost::Get().FrameStateChanged(this, state);
}

content::KeyboardEventProcessingResult DesktopFrame::PreHandleKeyboardEvent(
    content::WebContents* source,
    const input::NativeWebKeyboardEvent& event) {
  // Ctrl+Shift+F12 inspects the interface itself while it is being built;
  // F12 is the page's.
  constexpr int kInspectModifiers = blink::WebInputEvent::kControlKey | blink::WebInputEvent::kShiftKey;
  if (event.GetType() == input::NativeWebKeyboardEvent::Type::kRawKeyDown &&
      event.windows_key_code == ui::VKEY_F12 &&
      (event.GetModifiers() & blink::WebInputEvent::kKeyModifiers) == kInspectModifiers) {
    DevToolsWindow::OpenDevToolsWindow(source, DevToolsOpenedByAction::kUnknown);
    return content::KeyboardEventProcessingResult::HANDLED;
  }
  if (event.GetType() == input::NativeWebKeyboardEvent::Type::kRawKeyDown &&
      event.windows_key_code == ui::VKEY_ESCAPE && ExitPageFullscreen()) {
    return content::KeyboardEventProcessingResult::HANDLED;
  }
  // The interface's commands run before its own views see their keys, but
  // for keys that edit text, which a focused field sees first.
  return DesktopHost::Get().OfferKey(this, event, KeyStage::kBeforeInterface, source)
             ? content::KeyboardEventProcessingResult::HANDLED
             : content::KeyboardEventProcessingResult::NOT_HANDLED;
}

bool DesktopFrame::HandleKeyboardEvent(content::WebContents* source, const input::NativeWebKeyboardEvent& event) {
  // A field let go of keys that edit text, so their command runs.
  return DesktopHost::Get().OfferKey(this, event, KeyStage::kLetGo, source);
}

// The interface draws its own menus; Chromium's would offer a page's actions
// on Ohm's chrome.
bool DesktopFrame::HandleContextMenu(content::RenderFrameHost& render_frame_host,
                                     const content::ContextMenuParams& params) {
  return true;
}

void DesktopFrame::DraggableRegionsChanged(const std::vector<blink::mojom::DraggableRegionPtr>& regions,
                                           content::WebContents* contents) {
  if (client_view_) client_view_->SetDraggableRegion(gfx::DraggableRegionsToSkRegion(regions));
}

// The interface's renderer crashed or was killed, which let the window's
// pages go from their embeds. A renderer that ended normally was told to, as
// the browser quits. The interface loads again on a later turn: loading it
// from inside the renderer's death would reenter the renderer's host.
void DesktopFrame::PrimaryMainFrameRenderProcessGone(base::TerminationStatus status) {
  if (status == base::TERMINATION_STATUS_NORMAL_TERMINATION || status == base::TERMINATION_STATUS_STILL_RUNNING) {
    return;
  }
  if (finishing_ || browser_shutdown::IsTryingToQuit() || browser_shutdown::HasShutdownStarted()) return;
  const base::TimeTicks now = base::TimeTicks::Now();
  if (now - interface_died_ >= kRestoreSettle) interface_deaths_ = 0;
  interface_died_ = now;
  const base::TimeDelta delay = ++interface_deaths_ <= kRestoresAtOnce ? base::TimeDelta() : kRestoreRetry;
  restore_timer_.Start(FROM_HERE, delay, base::BindOnce(&DesktopFrame::RestoreInterface, base::Unretained(this)));
}

void DesktopFrame::RestoreInterface() {
  content::WebContents* contents = interface_contents();
  // DevTools, say, may have loaded it again already.
  if (finishing_ || !contents || !contents->IsCrashed()) return;
  content::NavigationController::LoadURLParams params(InterfaceURL(window_, kind_));
  params.transition_type = ui::PAGE_TRANSITION_AUTO_TOPLEVEL;
  params.should_replace_current_entry = true;
  contents->GetController().LoadURLWithParams(params);
}

}  // namespace ohm
