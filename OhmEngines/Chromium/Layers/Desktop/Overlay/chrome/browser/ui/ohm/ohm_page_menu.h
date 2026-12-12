#ifndef CHROME_BROWSER_UI_OHM_OHM_PAGE_MENU_H_
#define CHROME_BROWSER_UI_OHM_OHM_PAGE_MENU_H_

#include <memory>
#include <string>

class RenderViewContextMenuBase;

namespace content {
class WebContents;
}

namespace ohm {

class DesktopBridge;

// Chromium's context menu for `contents`, one of Ohm's pages, drawn by the
// interface of the window that embeds the page, as the window draws its own
// menus. Chromium's rows the Mac leaves out go (render_view_context_menu_mac
// in native-host.patch); the interface puts Ohm's rows around the rest, as
// the Mac's BrowserPageContextMenu does, and answers with the row the person
// chose. Takes `menu` and answers true when a window's interface draws it;
// otherwise leaves it for Chromium to show, as for a page no window shows.
bool PresentPageMenu(content::WebContents* contents, std::unique_ptr<RenderViewContextMenuBase>&& menu);

// `bridge`'s interface finished the page menu `token`: the person chose the
// row `choice`, or nothing when it is empty. Answers whether `token` names
// the menu showing in that window.
bool AnswerPageMenu(DesktopBridge* bridge, int token, const std::string& choice);

// The menu `bridge`'s interface shows, if any, closes unanswered, as the
// window or its interface goes.
void ClosePageMenu(DesktopBridge* bridge);

}  // namespace ohm

#endif  // CHROME_BROWSER_UI_OHM_OHM_PAGE_MENU_H_
