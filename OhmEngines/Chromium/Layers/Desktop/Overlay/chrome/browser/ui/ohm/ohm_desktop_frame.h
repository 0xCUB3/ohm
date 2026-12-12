#ifndef CHROME_BROWSER_UI_OHM_OHM_DESKTOP_FRAME_H_
#define CHROME_BROWSER_UI_OHM_OHM_DESKTOP_FRAME_H_

#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/process/kill.h"
#include "base/time/time.h"
#include "base/timer/timer.h"
#include "base/values.h"
#include "content/public/browser/web_contents_delegate.h"
#include "content/public/browser/web_contents_observer.h"
#include "ui/base/accelerators/accelerator.h"
#include "ui/events/event_handler.h"
#include "ui/gfx/geometry/rect.h"
#include "ui/gfx/native_ui_types.h"
#include "ui/views/widget/widget.h"
#include "ui/views/widget/widget_delegate.h"
#include "ui/views/widget/widget_observer.h"

class Browser;
class Profile;

namespace views {
class WebView;
class Widget;
}  // namespace views

namespace ohm {

class DesktopClientView;
class EnginePage;
enum class WindowKind;

// The backdrop the window asks the system to draw under the interface.
enum class WindowMaterial { kMica, kAcrylic };

// One Ohm window on the platforms whose interface Chromium draws: a widget
// whose whole client area is Ohm's interface, which embeds the window's
// pages itself. The interface draws the title bar too: the system keeps the
// window's border, shadow and corners, the interface's `app-region: drag`
// areas move the window, and the interface draws the window's buttons from
// the state the frame reports. The core names a browser window or the private
// window by `window`; a Quick Window's name is the shell's own.
//
// The window's kind decides its title, the size it opens at and the smallest
// it may be, and which interface it loads, as the Mac's BrowserMacWindowKind.
//
// Closing is the interface's: however the window is asked to close (its
// button, Alt+F4, the taskbar), the interface first tells the core, then
// confirms with Finish(). A window whose interface does not answer closes
// after a moment anyway. While the interface asks the person, as before
// quitting, it holds the close, again and again for as long as it asks, and
// a window whose interface stops holding closes once the hold runs out; or it
// keeps the window, and the next request asks again.
//
// Alt pressed and let go on its own opens the interface's app menu, as it
// opens a Windows app's menu bar.
//
// An interface whose renderer dies, crashed or killed, loads again in its
// window. The window's pages live on in the engine and the core.
class DesktopFrame : public views::WidgetDelegate,
                     public views::WidgetObserver,
                     public ui::AcceleratorTarget,
                     public ui::EventHandler,
                     public content::WebContentsDelegate,
                     public content::WebContentsObserver {
 public:
  // `launches` marks the window a launch opens before the core says which
  // saved window it is. The window opens at `bounds`, or at its kind's size
  // in the middle of the main display. A Quick Window shows `quick_request`.
  DesktopFrame(std::string window,
               Profile* profile,
               WindowKind kind,
               bool launches,
               std::optional<gfx::Rect> bounds = std::nullopt,
               std::string quick_request = std::string());
  DesktopFrame(const DesktopFrame&) = delete;
  DesktopFrame& operator=(const DesktopFrame&) = delete;
  ~DesktopFrame() override;

  // The size a window of `kind` opens at, and the smallest it may be.
  static gfx::Size SizeFor(WindowKind kind);
  static gfx::Size MinimumSizeFor(WindowKind kind);

  const std::string& window() const { return window_; }
  WindowKind kind() const { return kind_; }
  bool launches() const { return launches_; }
  bool defers_browser() const { return defers_browser_; }
  void set_defers_browser(bool defers) { defers_browser_ = defers; }
  // What a Quick Window shows, as its interface asked for it; empty for any
  // other window.
  const std::string& quick_request() const { return quick_request_; }

  // The Space and profile a blank window borrows for its lifetime.
  void SetBorrowedSpace(std::string space, std::string profile) {
    borrowed_space_ = std::move(space);
    borrowed_profile_ = std::move(profile);
  }
  const std::string& borrowed_space() const { return borrowed_space_; }
  const std::string& borrowed_profile() const { return borrowed_profile_; }

  // A source can discard its new tear-off frame if core placement fails.
  void set_tab_drop_source(std::string source) { tab_drop_source_ = std::move(source); }
  const std::string& tab_drop_source() const { return tab_drop_source_; }

  // Addresses the window opens in new tabs, which wait for its interface to
  // take them as it says hello.
  void AddOpens(std::vector<std::string> urls) {
    opens_.insert(opens_.end(), urls.begin(), urls.end());
  }
  std::vector<std::string> TakeOpens() { return std::exchange(opens_, {}); }
  bool finishing() const { return finishing_; }

  // Another app's window the Quick Window opened over, which gets the focus
  // back when it closes while the person is still in it.
  void set_return_window(gfx::AcceleratedWidget window) { return_window_ = window; }
  // Gives that window the focus back, if it is still there.
  void ReturnFocus();

  // The private window's profiles, which the engine lets go of once the
  // window has gone, as the interface named them when it closed it.
  void set_released_profiles(std::vector<std::string> profiles) { released_profiles_ = std::move(profiles); }
  const std::vector<std::string>& released_profiles() const { return released_profiles_; }
  // Becomes the saved window `window`, which a launch reopens.
  void Adopt(std::string window);
  views::Widget* widget() const { return widget_.get(); }
  // The view the interface draws in, which its coordinates are relative to.
  views::WebView* web_view() const { return web_view_; }
  // The interface's own contents.
  content::WebContents* interface_contents() const;
  // What the interface draws the window's buttons from: whether the window
  // is maximized, full screen, and the one in use.
  base::DictValue State() const;
  // The page whose exclusive access fills this frame, and the Browser that owns it.
  const Browser* fullscreen_browser() const { return fullscreen_browser_; }
  content::WebContents* fullscreen_contents() const { return fullscreen_contents_.get(); }
  void BeginPageFullscreen(const Browser* browser, content::WebContents* contents, std::string page);
  void EndPageFullscreen();
  void SetFullscreenDisclosure(std::optional<std::string> origin);
  bool ExitPageFullscreen();
  // When the window was last the one in use; later is greater.
  uint64_t activation() const { return activation_; }

  // Shows the window, in front of the others when `activates`.
  void Show(bool activates);

  // The maximize button in interface coordinates, empty when hidden.
  void SetMaximizeButtonBounds(gfx::Rect bounds);
  // Presents a system backdrop where the OS and its settings allow it.
  void SetWindowMaterial(WindowMaterial material, bool dark);
  // The aggregate of all active downloads, with no percentage when unknown.
  void SetDownloadProgress(bool transferring, std::optional<int> progress);
  // Closes the window now that the interface has told the core.
  void Finish();
  // The interface asks the person before it answers the request to close:
  // the window waits for it, up to kCloseHold from now.
  void HoldClose();
  // The interface keeps the window open after all; it hears the next
  // request to close again.
  void CancelClose();

  // views::WidgetDelegate:
  views::ClientView* CreateClientView(views::Widget* widget) override;
  std::unique_ptr<views::FrameView> CreateFrameView(views::Widget* widget) override;
  bool ShouldDescendIntoChildForEventHandling(gfx::NativeView child, const gfx::Point& location) override;

  // views::WidgetObserver:
  void OnWidgetClosing(views::Widget* widget) override;
  void OnWidgetActivationChanged(views::Widget* widget, bool active) override;
  void OnWidgetBoundsChanged(views::Widget* widget, const gfx::Rect& new_bounds) override;

  // A link pull is claimed only for a native press in a page this frame shows.
  void SetLinkPullPreference(bool enabled) { pulls_links_ = enabled; }
  bool BeginLinkPull(EnginePage& page, const GURL& url, const gfx::Point& screen_point);

  // ui::EventHandler:
  void OnMouseEvent(ui::MouseEvent* event) override;
  void OnKeyEvent(ui::KeyEvent* event) override;

  // ui::AcceleratorTarget:
  bool AcceleratorPressed(const ui::Accelerator& accelerator) override;
  bool CanHandleAccelerators() const override;

  // content::WebContentsDelegate:
  content::KeyboardEventProcessingResult PreHandleKeyboardEvent(content::WebContents* source,
                                                                const input::NativeWebKeyboardEvent& event) override;
  bool HandleKeyboardEvent(content::WebContents* source, const input::NativeWebKeyboardEvent& event) override;
  bool HandleContextMenu(content::RenderFrameHost& render_frame_host,
                         const content::ContextMenuParams& params) override;
  void DraggableRegionsChanged(const std::vector<blink::mojom::DraggableRegionPtr>& regions,
                               content::WebContents* contents) override;

  // content::WebContentsObserver:
  void PrimaryMainFrameRenderProcessGone(base::TerminationStatus status) override;

 private:
  class FullscreenPageObserver;

  struct LinkPress {
    gfx::Point origin;
    int flags;
  };

  struct LinkPull {
    base::WeakPtr<content::WebContents> contents;
    std::string page;
    std::string url;
    gfx::Point origin;
    base::TimeTicks started;
    uint64_t navigation;
  };

  void ReportLinkPull(const gfx::Point& point, bool released, bool cancelled, bool began = false);
  void CancelLinkPull();

  std::optional<bool> pulls_links_;
  std::optional<LinkPress> link_press_;
  std::optional<LinkPull> link_pull_;

  // Asked to close: the interface decides, and the window closes on its own
  // after kCloseTimeout if the interface never answers.
  void CloseRequested(views::Widget::ClosedReason reason);
  void InterceptClose();
  // Tells the interface when what State() answers changed.
  void ReportState();
  // Loads the interface again, for the window this frame is now, when its
  // renderer is still gone.
  void RestoreInterface();

  std::string window_;
  const WindowKind kind_;
  bool launches_;
  bool defers_browser_ = false;
  const std::string quick_request_;
  std::string borrowed_space_;
  std::string borrowed_profile_;
  std::string tab_drop_source_;
  std::vector<std::string> opens_;
  gfx::AcceleratedWidget return_window_ = gfx::kNullAcceleratedWidget;
  std::vector<std::string> released_profiles_;
  std::unique_ptr<views::Widget> widget_;
  raw_ptr<DesktopClientView> client_view_ = nullptr;
  raw_ptr<views::WebView> web_view_ = nullptr;
  std::string reported_state_;
  raw_ptr<const Browser> fullscreen_browser_ = nullptr;
  base::WeakPtr<content::WebContents> fullscreen_contents_;
  std::string fullscreen_page_;
  std::optional<std::string> fullscreen_origin_;
  std::unique_ptr<FullscreenPageObserver> fullscreen_observer_;
  // Whether the window is the one in use, as its widget last said.
  bool active_ = false;
  uint64_t activation_ = 0;
  bool finishing_ = false;
  base::OneShotTimer close_timeout_;
  // When the interface's renderer last died, and how many times in a row it
  // died soon after the time before.
  base::TimeTicks interface_died_;
  int interface_deaths_ = 0;
  base::OneShotTimer restore_timer_;
  base::WeakPtrFactory<DesktopFrame> weak_factory_{this};
};

}  // namespace ohm

#endif  // CHROME_BROWSER_UI_OHM_OHM_DESKTOP_FRAME_H_
