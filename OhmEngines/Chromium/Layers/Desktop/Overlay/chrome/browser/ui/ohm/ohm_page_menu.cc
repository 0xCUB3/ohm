#include "chrome/browser/ui/ohm/ohm_page_menu.h"

#include <optional>
#include <utility>
#include <vector>

#include "base/functional/bind.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_util.h"
#include "base/strings/utf_string_conversions.h"
#include "base/time/time.h"
#include "base/timer/timer.h"
#include "base/values.h"
#include "chrome/app/chrome_command_ids.h"
#include "chrome/browser/ui/ohm/ohm_desktop_frame.h"
#include "chrome/browser/ui/ohm/ohm_desktop_host.h"
#include "chrome/browser/ui/ohm/ohm_desktop_ui.h"
#include "chrome/browser/ui/ohm/ohm_engine_binding.h"
#include "chrome/browser/ui/ohm/ohm_engine_page.h"
#include "components/renderer_context_menu/render_view_context_menu_base.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/context_menu_params.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/browser/weak_document_ptr.h"
#include "third_party/blink/public/mojom/context_menu/context_menu.mojom.h"
#include "ui/aura/client/screen_position_client.h"
#include "ui/aura/window.h"
#include "ui/base/accelerators/accelerator.h"
#include "ui/base/models/menu_model.h"
#include "ui/base/mojom/menu_source_type.mojom.h"
#include "ui/gfx/text_utils.h"
#include "ui/menus/simple_menu_model.h"
#include "ui/views/controls/webview/webview.h"
#include "ui/views/view.h"

namespace ohm {

namespace {

// The spelling suggestions Chromium offers at most, which
// render_view_context_menu.cc numbers from IDC_SPELLCHECK_SUGGESTION_0.
constexpr int kSpellingSuggestions = 5;

// Chromium's rows that the Mac's page menu leaves out
// (render_view_context_menu_mac_cocoa.mm in native-host.patch), which this
// menu leaves out for the same reasons.
bool IsLeftOut(int command_id) {
  switch (command_id) {
    // These destinations need Chromium's profiles and Views windows; Ohm
    // routes links to its own Spaces and windows.
    case IDC_CONTENT_CONTEXT_OPENLINKNEWWINDOW:
    case IDC_CONTENT_CONTEXT_OPENLINKOFFTHERECORD:
    case IDC_CONTENT_CONTEXT_OPENLINKINPROFILE:
    // With one other profile, Chromium offers it as a row of its own instead
    // of the submenu above.
    case IDC_OPEN_LINK_IN_PROFILE_FIRST:
    case IDC_CONTENT_CONTEXT_OPENLINKBOOKMARKAPP:
    case IDC_CONTENT_CONTEXT_OPENLINKSPLITVIEW:
    // These open Views surfaces this build never creates, or depend on a
    // default search engine and sync the product does not have.
    case IDC_CONTENT_CONTEXT_GENERATE_QR_CODE:
    case IDC_CONTENT_CONTEXT_OPEN_IN_READING_MODE:
    case IDC_CONTENT_CONTEXT_LISTEN_TO_THIS_PAGE:
    case IDC_CONTENT_CONTEXT_SEARCHWEBFOR:
    case IDC_SEND_TAB_TO_SELF:
      return true;
    // Ohm offers its own device-wide spelling choice. Suggestions and
    // Add to Dictionary still use the engine's local spelling checker.
    case IDC_SPELLCHECK_MENU:
    case IDC_CONTENT_CONTEXT_LANGUAGE_SETTINGS:
    case IDC_CONTENT_CONTEXT_SPELLING_TOGGLE:
      return true;
    default:
      return false;
  }
}

// What the interface knows a row of Chromium's as, so it can place it, give
// it its icon, or run it itself, as Copy Link Address runs through Super
// Copy; nullptr for a row it shows as Chromium describes it.
const char* RoleFor(int command_id) {
  if (command_id >= IDC_SPELLCHECK_SUGGESTION_0 && command_id < IDC_SPELLCHECK_SUGGESTION_0 + kSpellingSuggestions) {
    return "spellingSuggestion";
  }
  switch (command_id) {
    case IDC_CONTENT_CONTEXT_OPENLINKNEWTAB:
      return "openLinkInNewTab";
    case IDC_CONTENT_CONTEXT_SAVELINKAS:
      return "saveLinkAs";
    case IDC_CONTENT_CONTEXT_COPYLINKLOCATION:
      return "copyLinkAddress";
    case IDC_CONTENT_CONTEXT_COPYLINKTEXT:
      return "copyLinkText";
    case IDC_CONTENT_CONTEXT_OPENIMAGENEWTAB:
      return "openImageInNewTab";
    case IDC_CONTENT_CONTEXT_SAVEIMAGEAS:
      return "saveImageAs";
    case IDC_CONTENT_CONTEXT_COPYIMAGE:
      return "copyImage";
    case IDC_CONTENT_CONTEXT_COPYIMAGELOCATION:
      return "copyImageAddress";
    case IDC_CONTENT_CONTEXT_SEARCHWEBFORIMAGE:
    case IDC_CONTENT_CONTEXT_SEARCHLENSFORIMAGE:
      return "searchImage";
    case IDC_CONTENT_CONTEXT_OPENAVNEWTAB:
      return "openMediaInNewTab";
    case IDC_CONTENT_CONTEXT_SAVEAVAS:
      return "saveMediaAs";
    case IDC_CONTENT_CONTEXT_COPYAVLOCATION:
      return "copyMediaAddress";
    case IDC_CONTENT_CONTEXT_COPYVIDEOFRAME:
      return "copyVideoFrame";
    case IDC_CONTENT_CONTEXT_LOOP:
      return "loop";
    case IDC_CONTENT_CONTEXT_CONTROLS:
      return "controls";
    case IDC_CONTENT_CONTEXT_PICTUREINPICTURE:
      return "pictureInPicture";
    case IDC_CONTENT_CONTEXT_ROTATECW:
      return "rotateClockwise";
    case IDC_CONTENT_CONTEXT_ROTATECCW:
      return "rotateCounterclockwise";
    case IDC_CONTENT_CONTEXT_UNDO:
      return "undo";
    case IDC_CONTENT_CONTEXT_REDO:
      return "redo";
    case IDC_CONTENT_CONTEXT_CUT:
      return "cut";
    case IDC_CONTENT_CONTEXT_COPY:
      return "copy";
    case IDC_CONTENT_CONTEXT_PASTE:
      return "paste";
    case IDC_CONTENT_CONTEXT_PASTE_AND_MATCH_STYLE:
      return "pasteAsPlainText";
    case IDC_CONTENT_CONTEXT_DELETE:
      return "delete";
    case IDC_CONTENT_CONTEXT_SELECTALL:
      return "selectAll";
    case IDC_CONTENT_CONTEXT_EMOJI:
      return "emoji";
    case IDC_SPELLCHECK_ADD_TO_DICTIONARY:
      return "addToDictionary";
    case IDC_WRITING_DIRECTION_MENU:
      return "writingDirection";
    case IDC_CONTENT_CONTEXT_TRANSLATE:
      return "translate";
    case IDC_BACK:
      return "back";
    case IDC_FORWARD:
      return "forward";
    case IDC_RELOAD:
      return "reload";
    case IDC_CONTENT_CONTEXT_RELOADFRAME:
      return "reloadFrame";
    case IDC_SAVE_PAGE:
      return "savePage";
    case IDC_PRINT:
      return "print";
    case IDC_ROUTE_MEDIA:
      return "cast";
    case IDC_VIEW_SOURCE:
    case IDC_CONTENT_CONTEXT_VIEWFRAMESOURCE:
      return "viewSource";
    case IDC_CONTENT_CONTEXT_INSPECTELEMENT:
    case IDC_CONTENT_CONTEXT_INSPECTBACKGROUNDPAGE:
      return "inspect";
    case IDC_CONTENT_CONTEXT_EXIT_FULLSCREEN:
      return "exitFullScreen";
    default:
      return nullptr;
  }
}

const char* KindName(ui::MenuModel::ItemType type) {
  switch (type) {
    case ui::MenuModel::TYPE_CHECK:
      return "check";
    case ui::MenuModel::TYPE_RADIO:
      return "radio";
    case ui::MenuModel::TYPE_SEPARATOR:
      return "separator";
    case ui::MenuModel::TYPE_SUBMENU:
    case ui::MenuModel::TYPE_ACTIONABLE_SUBMENU:
      return "submenu";
    case ui::MenuModel::TYPE_TITLE:
      return "title";
    default:
      return "command";
  }
}

const char* MediaTypeName(blink::mojom::ContextMenuDataMediaType type) {
  switch (type) {
    case blink::mojom::ContextMenuDataMediaType::kImage:
      return "image";
    case blink::mojom::ContextMenuDataMediaType::kVideo:
      return "video";
    case blink::mojom::ContextMenuDataMediaType::kAudio:
      return "audio";
    case blink::mojom::ContextMenuDataMediaType::kCanvas:
      return "canvas";
    case blink::mojom::ContextMenuDataMediaType::kFile:
      return "file";
    case blink::mojom::ContextMenuDataMediaType::kPlugin:
      return "plugin";
    default:
      return "none";
  }
}

// How the person asked for the menu: a pointer, the keyboard (the
// application key or Shift+F10), or touch.
const char* SourceName(ui::mojom::MenuSourceType source) {
  switch (source) {
    case ui::mojom::MenuSourceType::kMouse:
      return "mouse";
    case ui::mojom::MenuSourceType::kKeyboard:
      return "keyboard";
    case ui::mojom::MenuSourceType::kTouch:
    case ui::mojom::MenuSourceType::kTouchEditMenu:
    case ui::mojom::MenuSourceType::kLongPress:
    case ui::mojom::MenuSourceType::kLongTap:
    case ui::mojom::MenuSourceType::kTouchHandle:
      return "touch";
    default:
      return "other";
  }
}

// Whether `model` still holds a spelling suggestion Chromium has yet to fill
// in: on Windows it asks the system's spellchecker after building the menu,
// and the suggestions stand as untitled rows until the answer arrives.
bool AwaitsSuggestions(const ui::MenuModel& model) {
  for (size_t index = 0; index < model.GetItemCount(); ++index) {
    const int command_id = model.GetCommandIdAt(index);
    if (command_id >= IDC_SPELLCHECK_SUGGESTION_0 && command_id < IDC_SPELLCHECK_SUGGESTION_0 + kSpellingSuggestions &&
        model.IsVisibleAt(index) && model.GetLabelAt(index).empty()) {
      return true;
    }
  }
  return false;
}

// One page menu a window's interface shows: Chromium's menu for the page,
// and each of its rows by the token the interface names it by. The page is
// watched so a menu whose page goes goes with it.
class PendingMenu : public content::WebContentsObserver {
 public:
  // `page` and `params` are what the interface hears of the page the menu
  // is for.
  PendingMenu(int token,
              content::WebContents* contents,
              std::unique_ptr<RenderViewContextMenuBase> menu,
              DesktopBridge* bridge,
              content::WeakDocumentPtr document,
              std::string page,
              base::DictValue params)
      : WebContentsObserver(contents),
        token_(token),
        menu_(std::move(menu)),
        bridge_(bridge),
        document_(std::move(document)),
        page_(std::move(page)),
        params_(std::move(params)) {}
  PendingMenu(const PendingMenu&) = delete;
  PendingMenu& operator=(const PendingMenu&) = delete;
  ~PendingMenu() override = default;

  int token() const { return token_; }
  DesktopBridge* bridge() const { return bridge_; }

  // The menu shows, as Chromium's own menu tells its model, and goes to the
  // interface once Chromium has filled in its rows, or after kSuggestionWait
  // without them.
  void Show() {
    Model()->MenuWillShow();
    deadline_ = base::TimeTicks::Now() + kSuggestionWait;
    SendWhenFilled();
  }

  // Runs the row `choice` names, when there is one and it can run now, then
  // closes the menu, which tells the page it closed.
  void Finish(const std::string& choice) {
    filling_.Stop();
    base::WeakPtr<content::WebContents> contents = web_contents()->GetWeakPtr();
    size_t row = 0;
    if (base::StringToSizeT(choice, &row) && row < rows_.size()) {
      ui::MenuModel* model = rows_[row].model;
      size_t index = 0;
      if (ui::MenuModel::GetModelAndIndexForCommandId(rows_[row].command_id, &model, &index) &&
          model == rows_[row].model && model->IsVisibleAt(index) && model->IsEnabledAt(index) &&
          model->GetTypeAt(index) != ui::MenuModel::TYPE_SEPARATOR &&
          model->GetTypeAt(index) != ui::MenuModel::TYPE_SUBMENU) {
        if (Allowed(model->GetCommandIdAt(index))) {
          model->ActivatedAt(index, 0);
        }
      }
    }
    // The command may have closed the page. The model's own MenuWillClose
    // tells the menu on a later turn, when this menu is gone, so the menu
    // hears it now.
    if (contents) menu_->MenuClosed(Model());
  }

  // content::WebContentsObserver:
  void WebContentsDestroyed() override;

 private:
  struct Row {
    raw_ptr<ui::MenuModel> model;
    int command_id;
  };

  // How long the menu waits for Chromium's spelling suggestions, and how
  // often it looks for them meanwhile.
  static constexpr base::TimeDelta kSuggestionWait = base::Milliseconds(500);
  static constexpr base::TimeDelta kSuggestionPoll = base::Milliseconds(20);

  // The menu's own model, which only its toolkit's Show reaches mutably.
  ui::SimpleMenuModel* Model() { return const_cast<ui::SimpleMenuModel*>(&menu_->menu_model()); }

  bool Allowed(int command) const {
    DesktopHost& host = DesktopHost::Get();
    if (command == IDC_CONTENT_CONTEXT_COPY || command == IDC_CONTENT_CONTEXT_CUT) {
      return !host.HasFilledLogin(*web_contents());
    }
    if (command == IDC_CONTENT_CONTEXT_INSPECTELEMENT ||
        command == IDC_CONTENT_CONTEXT_INSPECTBACKGROUNDPAGE) {
      auto* source = document_.AsRenderFrameHostIfValid();
      return source && source->IsActive() &&
             source->GetMainFrame() == web_contents()->GetPrimaryMainFrame() &&
             host.CanOpenInspector(bridge_, *web_contents());
    }
    return true;
  }

  void SendWhenFilled() {
    if (AwaitsSuggestions(*Model()) && base::TimeTicks::Now() < deadline_) {
      if (!filling_.IsRunning()) {
        filling_.Start(FROM_HERE, kSuggestionPoll,
                       base::BindRepeating(&PendingMenu::SendWhenFilled, base::Unretained(this)));
      }
      return;
    }
    filling_.Stop();
    rows_.clear();
    bridge_->PageMenu(token_, page_, std::move(params_), RowsOf(Model()));
  }

  // The model's rows, and its submenus' within them, each with its token.
  // A row Chromium never titled, as a spelling suggestion that did not
  // arrive, is left out.
  base::ListValue RowsOf(ui::MenuModel* model) {
    base::ListValue rows;
    for (size_t index = 0; index < model->GetItemCount(); ++index) {
      const int command_id = model->GetCommandIdAt(index);
      const ui::MenuModel::ItemType type = model->GetTypeAt(index);
      const std::u16string title = gfx::RemoveAccelerator(model->GetLabelAt(index));
      if (!model->IsVisibleAt(index) ||
          (type != ui::MenuModel::TYPE_SEPARATOR && (IsLeftOut(command_id) || title.empty()))) {
        continue;
      }
      base::DictValue row;
      row.Set("token", base::NumberToString(rows_.size()));
      rows_.push_back({model, command_id});
      row.Set("commandId", command_id);
      row.Set("kind", KindName(type));
      if (type != ui::MenuModel::TYPE_SEPARATOR) {
        row.Set("title", base::UTF16ToUTF8(title));
        row.Set("enabled", model->IsEnabledAt(index) && Allowed(command_id));
        row.Set("checked", model->IsItemCheckedAt(index));
        ui::Accelerator accelerator;
        if (model->GetAcceleratorAt(index, &accelerator)) {
          row.Set("keys", base::DictValue()
                              .Set("key", static_cast<int>(accelerator.key_code()))
                              .Set("control", accelerator.IsCtrlDown())
                              .Set("shift", accelerator.IsShiftDown())
                              .Set("alt", accelerator.IsAltDown()));
        }
        if (const char* role = RoleFor(command_id)) row.Set("role", role);
      }
      if (ui::MenuModel* submenu = model->GetSubmenuModelAt(index)) row.Set("submenu", RowsOf(submenu));
      rows.Append(std::move(row));
    }
    return rows;
  }

  const int token_;
  std::unique_ptr<RenderViewContextMenuBase> menu_;
  raw_ptr<DesktopBridge> bridge_;
  const content::WeakDocumentPtr document_;
  const std::string page_;
  base::DictValue params_;
  std::vector<Row> rows_;
  base::TimeTicks deadline_;
  base::RepeatingTimer filling_;
};

// The one page menu showing, in whichever window: Chromium shows one at a
// time, and a page whose menu shows asks for no other until it closes.
std::unique_ptr<PendingMenu>& Showing() {
  static base::NoDestructor<std::unique_ptr<PendingMenu>> showing;
  return *showing;
}

void PendingMenu::WebContentsDestroyed() {
  // The page went with its menu; nothing is left to close.
  Observe(nullptr);
  if (Showing().get() == this) Showing().reset();
}

// Closes the menu showing, without a choice.
void CloseShowing() {
  if (std::unique_ptr<PendingMenu> pending = std::move(Showing())) pending->Finish(std::string());
}

// What the interface hears of where a menu was opened, at `point` in the
// interface, and of what it was opened on.
base::DictValue Describe(const content::ContextMenuParams& params,
                         const gfx::Point& point,
                         bool filled_login) {
  base::DictValue described;
  described.Set("x", point.x());
  described.Set("y", point.y());
  described.Set("source", SourceName(params.source_type));
  described.Set("linkUrl", params.link_url.is_valid() ? params.link_url.spec() : std::string());
  described.Set("linkText", base::UTF16ToUTF8(params.link_text));
  described.Set("srcUrl", params.src_url.is_valid() ? params.src_url.spec() : std::string());
  described.Set("mediaType", MediaTypeName(params.media_type));
  described.Set("hasImageContents", params.has_image_contents);
  described.Set("selectionText", filled_login ? std::string() : base::UTF16ToUTF8(params.selection_text));
  described.Set("isEditable", params.is_editable);
  described.Set("canCheckSpelling",
                params.is_editable && !filled_login &&
                    params.form_control_type != blink::mojom::FormControlType::kInputPassword);
  described.Set("misspelledWord", filled_login ? std::string() : base::UTF16ToUTF8(params.misspelled_word));
  described.Set("pageUrl", params.page_url.is_valid() ? params.page_url.spec() : std::string());
  described.Set("frameUrl", params.frame_url.is_valid() ? params.frame_url.spec() : std::string());
  return described;
}

}  // namespace

bool PresentPageMenu(content::WebContents* contents, std::unique_ptr<RenderViewContextMenuBase>&& menu) {
  DesktopHost& host = DesktopHost::Get();
  if (!menu || !contents || !host.started()) return false;
  EnginePage* page = EngineBinding::Get().PageFor(contents);
  DesktopBridge* bridge = page ? host.BridgeShowing(contents) : nullptr;
  DesktopFrame* frame = bridge ? host.FrameFor(bridge->Window()) : nullptr;
  if (!bridge || !bridge->IsJavascriptAllowed() || !frame || !frame->web_view()) return false;
  CloseShowing();

  // The point is in the coordinates of the page's root view, which the
  // interface's view embeds it in; the interface draws the menu in its own,
  // whose CSS pixels are its view's DIPs at the interface's zoom, as
  // RenderViewContextMenuViews::Show places Chromium's.
  const content::ContextMenuParams& params = menu->params();
  gfx::Point point(params.x, params.y);
  aura::Window* target = contents->GetNativeView();
  if (aura::Window* root = target ? target->GetRootWindow() : nullptr) {
    if (aura::client::ScreenPositionClient* client = aura::client::GetScreenPositionClient(root)) {
      client->ConvertPointToScreen(target, &point);
    }
  }
  views::View::ConvertPointFromScreen(frame->web_view(), &point);
  base::DictValue described = Describe(params, point, host.HasFilledLogin(*contents));
  auto* source = menu->GetRenderFrameHost();
  described.Set("isMainFrame", source == contents->GetPrimaryMainFrame());

  static int tokens = 0;
  Showing() = std::make_unique<PendingMenu>(
      ++tokens, contents, std::move(menu), bridge,
      source ? source->GetWeakDocumentPtr() : content::WeakDocumentPtr(),
      base::ToLowerASCII(page->key()), std::move(described));
  Showing()->Show();
  return true;
}

bool AnswerPageMenu(DesktopBridge* bridge, int token, const std::string& choice) {
  PendingMenu* showing = Showing().get();
  if (!showing || showing->token() != token || showing->bridge() != bridge) return false;
  std::unique_ptr<PendingMenu> pending = std::move(Showing());
  pending->Finish(choice);
  return true;
}

void ClosePageMenu(DesktopBridge* bridge) {
  if (Showing() && Showing()->bridge() == bridge) CloseShowing();
}

}  // namespace ohm
