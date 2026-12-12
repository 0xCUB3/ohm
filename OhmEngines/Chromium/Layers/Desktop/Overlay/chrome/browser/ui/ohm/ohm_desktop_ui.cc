#include "chrome/browser/ui/ohm/ohm_desktop_ui.h"

#include <UserConsentVerifierInterop.h>
#include <windows.data.xml.dom.h>
#include <windows.foundation.h>
#include <windows.ui.notifications.h>
#include <windows.security.credentials.ui.h>
#include <wrl/client.h>

#include <algorithm>
#include <cmath>
#include <map>
#include <memory>
#include <optional>
#include <set>
#include <utility>

#include "base/base64.h"
#include "base/environment.h"
#include "base/files/file.h"
#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/files/important_file_writer.h"
#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/i18n/file_util_icu.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/memory/ref_counted_memory.h"
#include "base/numerics/safe_conversions.h"
#include "base/path_service.h"
#include "base/strings/escape.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_util.h"
#include "base/strings/string_view_util.h"
#include "base/strings/utf_string_conversions.h"
#include "base/task/bind_post_task.h"
#include "base/task/sequenced_task_runner.h"
#include "base/task/thread_pool.h"
#include "base/uuid.h"
#include "base/win/core_winrt_util.h"
#include "base/win/hstring_reference.h"
#include "base/win/post_async_results.h"
#include "base/win/scoped_hstring.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/extensions/extension_action_runner.h"
#include "chrome/browser/extensions/extension_view_host.h"
#include "chrome/browser/extensions/extension_view_host_factory.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/ui/browser.h"
#include "chrome/browser/ui/ohm/ohm_desktop_default_browser.h"
#include "chrome/browser/ui/ohm/ohm_desktop_updates.h"
#include "chrome/browser/ui/ohm/ohm_engine_binding.h"
#include "chrome/browser/ui/ohm/ohm_engine_browsers.h"
#include "chrome/browser/ui/ohm/ohm_engine_extensions.h"
#include "chrome/browser/ui/ohm/ohm_engine_page.h"
#include "chrome/browser/ui/ohm/ohm_engine_profiles.h"
#include "chrome/browser/ui/ohm/ohm_page_menu.h"
#include "chrome/browser/ui/extensions/extension_popup_types.h"
#include "chrome/browser/ui/views/extensions/extension_popup.h"
#include "chrome/browser/certificate_viewer.h"
#include "chrome/browser/platform_util.h"
#include "chrome/browser/printing/print_view_manager_common.h"
#include "chrome/common/pref_names.h"
#include "components/prefs/pref_service.h"
#include "chrome/browser/ui/ohm/ohm_desktop_frame.h"
#include "chrome/browser/ui/ohm/ohm_desktop_host.h"
#include "chrome/browser/ui/select_file_policy/chrome_select_file_policy.h"
#include "chrome/common/chrome_paths.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/render_widget_host_view.h"
#include "components/sessions/content/session_tab_helper.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_delegate.h"
#include "extensions/browser/extension_action.h"
#include "extensions/browser/extension_action_manager.h"
#include "extensions/common/extension.h"
#include "content/public/browser/web_ui.h"
#include "content/public/browser/web_ui_data_source.h"
#include "net/base/filename_util.h"
#include "net/base/load_flags.h"
#include "net/base/net_errors.h"
#include "net/base/url_util.h"
#include "net/cert/x509_certificate.h"
#include "net/http/http_response_headers.h"
#include "net/traffic_annotation/network_traffic_annotation.h"
#include "net/url_request/redirect_info.h"
#include "services/network/public/cpp/resource_request.h"
#include "services/network/public/cpp/shared_url_loader_factory.h"
#include "services/network/public/cpp/simple_url_loader.h"
#include "services/network/public/mojom/content_security_policy.mojom.h"
#include "services/network/public/mojom/url_response_head.mojom.h"
#include "third_party/blink/public/common/input/web_input_event.h"
#include "third_party/blink/public/common/input/web_mouse_wheel_event.h"
#include "ui/base/accelerators/accelerator.h"
#include "ui/base/accelerators/menu_label_accelerator_util.h"
#include "ui/base/clipboard/clipboard.h"
#include "ui/base/clipboard/scoped_clipboard_writer.h"
#include "ui/base/data_transfer_policy/data_transfer_endpoint.h"
#include "ui/base/mojom/menu_source_type.mojom.h"
#include "ui/events/event_constants.h"
#include "ui/events/keycodes/keyboard_codes.h"
#include "ui/menus/simple_menu_model.h"
#include "ui/shell_dialogs/select_file_dialog.h"
#include "ui/shell_dialogs/selected_file_info.h"
#include "ui/views/controls/menu/menu_runner.h"
#include "ui/views/controls/webview/webview.h"
#include "ui/views/view.h"
#include "ui/views/widget/widget.h"
#include "ui/views/win/hwnd_util.h"
#include "url/gurl.h"
#include "url/url_constants.h"

#if BUILDFLAG(IS_WIN)
#include "chrome/browser/webshare/win/share_operation.h"
#endif

namespace ohm {

namespace toast_api = ABI::Windows::UI::Notifications;

namespace {

// The person's own search engine, asked as they type: a request they direct,
// wherever it goes, which the network's request policy lets reach Google.
constexpr net::NetworkTrafficAnnotationTag kSearchSuggestionsAnnotation =
    net::DefineNetworkTrafficAnnotation("ohm_search_suggestions", R"(
      semantics {
        sender: "Ohm command palette"
        description: "Asks the person's search engine for suggestions for what they type in the command palette, as the Mac app asks."
        trigger: "Typing in the command palette, while search suggestions are on."
        data: "The text typed, in the search engine's suggestion address."
        destination: OTHER
      }
      policy {
        cookies_allowed: NO
        setting: "Search suggestions in Settings, and each Space's own choice."
      })");

constexpr int64_t kMaximumFetchBytes = 64 * 1024;

// Reads one of the interface's files. A path that leaves the interface's
// folder answers nothing.
void ServeInterfaceFile(const base::FilePath& root,
                        const std::string& path,
                        content::WebUIDataSource::GotDataCallback callback) {
  std::string relative = path.substr(0, path.find_first_of("?#"));
  if (relative.empty()) relative = "index.html";
  if (relative.find("..") != std::string::npos || !base::IsStringASCII(relative)) {
    std::move(callback).Run(nullptr);
    return;
  }
  const base::FilePath file = root.AppendASCII(relative).NormalizePathSeparators();
  if (!root.IsParent(file)) {
    std::move(callback).Run(nullptr);
    return;
  }
  base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_BLOCKING},
      base::BindOnce(
          [](const base::FilePath& file) -> scoped_refptr<base::RefCountedMemory> {
            std::string contents;
            if (!base::ReadFileToString(file, &contents)) return nullptr;
            return base::MakeRefCounted<base::RefCountedString>(std::move(contents));
          },
          file),
      std::move(callback));
}

std::vector<uint8_t> BytesAt(const base::ListValue& arguments, size_t index) {
  if (index >= arguments.size() || !arguments[index].is_string()) return {};
  return base::Base64Decode(arguments[index].GetString()).value_or(std::vector<uint8_t>());
}

std::string StringAt(const base::ListValue& arguments, size_t index) {
  return index < arguments.size() && arguments[index].is_string() ? arguments[index].GetString() : std::string();
}

CoreReply Text(const std::string& text) {
  return {OHM_OK, std::vector<uint8_t>(text.begin(), text.end())};
}

// A suggested name as a file may take it: its last component, with illegal
// characters replaced and reserved Windows names prefixed with an underscore.
base::FilePath SafeFilename(const std::string& suggested) {
  base::FilePath::StringType name = base::FilePath::FromUTF8Unsafe(suggested).BaseName().value();
  base::i18n::ReplaceIllegalCharactersInPath(&name, '_');
  if (name.empty() || name == FILE_PATH_LITERAL(".") || name == FILE_PATH_LITERAL("..")) {
    name = FILE_PATH_LITERAL("download");
  }
#if BUILDFLAG(IS_WIN)
  if (base::IsReservedNameOnWindows(name)) {
    name.insert(name.begin(), L'_');
  }
#endif
  return base::FilePath(name);
}

// A finished download's file, from the destination its record names: a path,
// or a file URL. Empty for anything else.
base::FilePath DownloadPath(const std::string& destination) {
  base::FilePath path;
  if (base::StartsWith(destination, "file:", base::CompareCase::INSENSITIVE_ASCII)) {
    if (!net::FileURLToFilePath(GURL(destination), &path)) return {};
  } else {
    path = base::FilePath::FromUTF8Unsafe(destination);
  }
  return path.IsAbsolute() && !path.ReferencesParent() ? path : base::FilePath();
}

// One of the system's file dialogs over the window `owner` shows, as Chromium
// shows them: Save As, Open for one file or several, or a folder. It keeps
// itself until it answers with the chosen paths, or none when the person
// cancels. `types` limits the files it offers, and `suggested` names where
// it starts and a file to save.
class FileDialog : public ui::SelectFileDialog::Listener {
 public:
  using Done = base::OnceCallback<void(std::vector<base::FilePath>)>;

  static void Show(content::WebContents* owner,
                   ui::SelectFileDialog::Type type,
                   const std::u16string& title,
                   const base::FilePath& suggested,
                   std::optional<ui::SelectFileDialog::FileTypeInfo> types,
                   Done done) {
    auto* dialog = new FileDialog(std::move(done), std::move(types));
    dialog->dialog_ = ui::SelectFileDialog::Create(dialog, std::make_unique<ChromeSelectFilePolicy>(owner));
    base::FilePath::StringType extension =
        type == ui::SelectFileDialog::SELECT_SAVEAS_FILE ? suggested.Extension() : base::FilePath::StringType();
    if (!extension.empty()) extension.erase(0, 1);
    const ui::SelectFileDialog::FileTypeInfo* offered = dialog->types_ ? &*dialog->types_ : nullptr;
    dialog->dialog_->SelectFile(type, title, suggested, offered, offered ? 1 : 0, extension,
                                owner->GetTopLevelNativeWindow());
  }

  // The Save As dialog for one download.
  static void SaveDownload(content::WebContents* owner,
                           const base::FilePath& suggested,
                           base::OnceCallback<void(base::FilePath)> done) {
    Show(owner, ui::SelectFileDialog::SELECT_SAVEAS_FILE, u"Save Download", suggested, std::nullopt,
         base::BindOnce(
             [](base::OnceCallback<void(base::FilePath)> done, std::vector<base::FilePath> paths) {
               std::move(done).Run(paths.empty() ? base::FilePath() : paths.front());
             },
             std::move(done)));
  }

  void FileSelected(const ui::SelectedFileInfo& file, int index) override { Finish({file.file_path}); }
  void MultiFilesSelected(const std::vector<ui::SelectedFileInfo>& files) override {
    std::vector<base::FilePath> paths;
    for (const ui::SelectedFileInfo& file : files) paths.push_back(file.file_path);
    Finish(std::move(paths));
  }
  void FileSelectionCanceled() override { Finish({}); }

 private:
  FileDialog(Done done, std::optional<ui::SelectFileDialog::FileTypeInfo> types)
      : done_(std::move(done)), types_(std::move(types)) {}
  ~FileDialog() override {
    if (dialog_) dialog_->ListenerDestroyed();
  }

  void Finish(std::vector<base::FilePath> paths) {
    // Windows calls the listener before EndRun restores the owner. Running
    // the continuation inline can mistake the disabled owner for lost focus.
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(std::move(done_), std::move(paths)));
    delete this;
  }

  Done done_;
  std::optional<ui::SelectFileDialog::FileTypeInfo> types_;
  scoped_refptr<ui::SelectFileDialog> dialog_;
};

// The files an Open dialog offers, from the interface's filters, each
// {description, extensions}: one choice per filter, in its order.
std::optional<ui::SelectFileDialog::FileTypeInfo> FileTypes(const std::string& filters) {
  std::optional<base::ListValue> list = base::JSONReader::ReadList(filters, base::JSON_PARSE_RFC);
  if (!list) return std::nullopt;
  ui::SelectFileDialog::FileTypeInfo types;
  for (const base::Value& entry : *list) {
    const base::DictValue* filter = entry.GetIfDict();
    const std::string* description = filter ? filter->FindString("description") : nullptr;
    const base::ListValue* extensions = filter ? filter->FindList("extensions") : nullptr;
    if (!description || !extensions) return std::nullopt;
    std::vector<base::FilePath::StringType> names;
    for (const base::Value& extension : *extensions) {
      if (!extension.is_string() || extension.GetString().empty() || !base::IsStringASCII(extension.GetString())) {
        return std::nullopt;
      }
      names.push_back(base::UTF8ToWide(extension.GetString()));
    }
    if (names.empty()) return std::nullopt;
    types.extensions.push_back(std::move(names));
    types.extension_description_overrides.push_back(base::UTF8ToUTF16(*description));
  }
  if (types.extensions.empty()) return std::nullopt;
  return types;
}

// Writes `bytes` to `path` whole, or leaves what was there.
bool WriteWhole(const base::FilePath& path, const std::vector<uint8_t>& bytes) {
  return base::ImportantFileWriter::WriteFileAtomically(path, base::as_string_view(base::span(bytes)));
}

// Password file contents stay in the native lane and are cleared on every exit.
class PasswordFileContents {
 public:
  ~PasswordFileContents() {
    if (!data.empty()) ::SecureZeroMemory(data.data(), data.size());
  }

  std::string data;
};

std::unique_ptr<PasswordFileContents> ReadPasswordFile(const base::FilePath& path) {
  constexpr size_t kReadLimit = 16 * 1024 * 1024 + 1;
  auto contents = std::make_unique<PasswordFileContents>();
  if (!base::ReadFileToStringWithMaxSize(path, &contents->data, kReadLimit) &&
      contents->data.size() != kReadLimit) return nullptr;
  return contents;
}

bool WritePasswordFile(const base::FilePath& path, std::unique_ptr<PasswordFileContents> contents) {
  return base::ImportantFileWriter::WriteFileAtomically(path, contents->data);
}

ohm_status_t OHM_CALL ReceivePasswordFile(void* target, const uint8_t* bytes, size_t size) {
  static_cast<PasswordFileContents*>(target)->data.assign(reinterpret_cast<const char*>(bytes), size);
  return OHM_OK;
}

CoreReply PasswordImportUnavailable() {
  return Text(R"({"imported":0,"skipped":0,"rejected":0,"error":"Choose the password file again to import it."})");
}

// The folder the core keeps the session in (see the interface's boot), and
// its recovery checkpoint's name (BrowserSessionRecovery).
base::FilePath SessionDirectory() {
  return base::PathService::CheckedGet(chrome::DIR_USER_DATA).Append(FILE_PATH_LITERAL("Ohm"));
}
constexpr base::FilePath::CharType kRecoveryCheckpoint[] = FILE_PATH_LITERAL("session.recovery.sqlite");

}  // namespace

// A menu the interface asks for, run as Windows' own context menus are, as
// Chromium's are: the interface describes its items, each {id, title, enabled,
// checked, shortcut {key, control, shift, alt}, submenu} or {separator}, and
// hears which one the person chose, or none.
class InterfaceMenu : public ui::SimpleMenuModel::Delegate {
 public:
  using Done = base::OnceCallback<void(std::optional<std::string>)>;

  InterfaceMenu(const base::ListValue& items, Done done)
      : model_(std::make_unique<ui::SimpleMenuModel>(this)), done_(std::move(done)) {
    Build(*model_, items);
  }

  // Runs the menu with its top left corner at `point`, in screen coordinates.
  void Run(views::Widget* widget, const gfx::Point& point) {
    runner_ = std::make_unique<views::MenuRunner>(
        model_.get(), views::MenuRunner::CONTEXT_MENU | views::MenuRunner::HAS_MNEMONICS,
        base::BindRepeating(&InterfaceMenu::Closed, base::Unretained(this)));
    runner_->RunMenuAt(widget, nullptr, gfx::Rect(point, gfx::Size()), views::MenuAnchorPosition::kTopLeft,
                       ui::mojom::MenuSourceType::kMouse);
  }

  // ui::SimpleMenuModel::Delegate:
  bool IsCommandIdChecked(int command_id) const override { return checked_.contains(command_id); }
  bool IsCommandIdEnabled(int command_id) const override { return !disabled_.contains(command_id); }
  bool GetAcceleratorForCommandId(int command_id, ui::Accelerator* accelerator) const override {
    const auto found = accelerators_.find(command_id);
    if (found == accelerators_.end()) return false;
    *accelerator = found->second;
    return true;
  }
  void ExecuteCommand(int command_id, int event_flags) override {
    if (command_id >= 0 && static_cast<size_t>(command_id) < ids_.size()) chosen_ = ids_[command_id];
  }

 private:
  void Build(ui::SimpleMenuModel& model, const base::ListValue& items) {
    for (const base::Value& entry : items) {
      const base::DictValue* item = entry.GetIfDict();
      if (!item) continue;
      if (item->FindBool("separator").value_or(false)) {
        model.AddSeparator(ui::NORMAL_SEPARATOR);
        continue;
      }
      const std::string* title = item->FindString("title");
      if (!title) continue;
      // An ampersand in a title is the title's own, not a mnemonic.
      const std::u16string label = ui::EscapeMenuLabelAmpersands(base::UTF8ToUTF16(*title));
      const int command = static_cast<int>(ids_.size());
      const std::string* id = item->FindString("id");
      ids_.push_back(id ? *id : std::string());
      if (const base::ListValue* children = item->FindList("submenu")) {
        auto submenu = std::make_unique<ui::SimpleMenuModel>(this);
        Build(*submenu, *children);
        model.AddSubMenu(command, label, submenu.get());
        submenus_.push_back(std::move(submenu));
      } else if (const std::optional<bool> checked = item->FindBool("checked")) {
        model.AddCheckItem(command, label);
        if (*checked) checked_.insert(command);
      } else {
        model.AddItem(command, label);
      }
      if (!item->FindBool("enabled").value_or(true)) disabled_.insert(command);
      if (const base::DictValue* keys = item->FindDict("shortcut")) {
        int flags = ui::EF_NONE;
        if (keys->FindBool("control").value_or(false)) flags |= ui::EF_CONTROL_DOWN;
        if (keys->FindBool("shift").value_or(false)) flags |= ui::EF_SHIFT_DOWN;
        if (keys->FindBool("alt").value_or(false)) flags |= ui::EF_ALT_DOWN;
        accelerators_.emplace(command, ui::Accelerator(static_cast<ui::KeyboardCode>(keys->FindInt("key").value_or(0)), flags));
      }
    }
  }

  // The chosen item, if any, ran before the menu closed; the answer goes once.
  void Closed() {
    if (done_) std::move(done_).Run(chosen_);
  }

  std::unique_ptr<ui::SimpleMenuModel> model_;
  std::vector<std::unique_ptr<ui::SimpleMenuModel>> submenus_;
  // Each command's id as the interface named it, by command.
  std::vector<std::string> ids_;
  std::set<int> disabled_;
  std::set<int> checked_;
  std::map<int, ui::Accelerator> accelerators_;
  std::unique_ptr<views::MenuRunner> runner_;
  std::optional<std::string> chosen_;
  Done done_;
};

OhmDesktopUI::OhmDesktopUI(content::WebUI* web_ui) : content::WebUIController(web_ui) {
  content::WebUIDataSource* source = content::WebUIDataSource::CreateAndAdd(
      web_ui->GetWebContents()->GetBrowserContext(), kOhmDesktopHost);
  source->SetRequestFilter(base::BindRepeating([](const std::string&) { return true; }),
                           base::BindRepeating(&ServeInterfaceFile, DesktopHost::Get().interface_directory()));
  using network::mojom::CSPDirectiveName;
  source->OverrideContentSecurityPolicy(CSPDirectiveName::ScriptSrc, "script-src 'self';");
  source->OverrideContentSecurityPolicy(CSPDirectiveName::StyleSrc, "style-src 'self' 'unsafe-inline';");
  // Tabs show their sites' icons, which come from the sites themselves.
  source->OverrideContentSecurityPolicy(CSPDirectiveName::ImgSrc, "img-src 'self' https: http: data: blob:;");
  source->OverrideContentSecurityPolicy(CSPDirectiveName::FontSrc, "font-src 'self' data:;");
  // The window's pages are surface embeds.
  source->OverrideContentSecurityPolicy(CSPDirectiveName::ObjectSrc, "object-src 'self';");
  source->DisableTrustedTypesCSP();
  web_ui->AddMessageHandler(std::make_unique<DesktopBridge>());
}

OhmDesktopUI::~OhmDesktopUI() = default;

WEB_UI_CONTROLLER_TYPE_IMPL(OhmDesktopUI)

// A toast belongs to this running interface and keeps the native callbacks
// until Windows answers, the document takes it down, or the window goes.
class DesktopBridge::WebToast {
 public:
  using Finished = base::RepeatingCallback<void(bool)>;

  explicit WebToast(base::Value id) : id(std::move(id)) {}
  ~WebToast() {
    if (!toast_) return;
    if (activated_) toast_->remove_Activated(*activated_);
    if (dismissed_) toast_->remove_Dismissed(*dismissed_);
    if (failed_) toast_->remove_Failed(*failed_);
    if (!shown_) return;
    notifier_->Hide(toast_.Get());
    if (history_) history_->RemoveGroupedTagWithId(tag_.get(), Group().get(), app_.get());
  }

  bool Show(const std::string& token, const std::string& title, const std::string& body,
            const std::string& origin, bool silent, Finished finished) {
    namespace dom = ABI::Windows::Data::Xml::Dom;
    using base::win::ScopedHString;
    using Microsoft::WRL::ComPtr;
    const auto text = [](const std::string& value) {
      return L"<text>" + base::UTF8ToWide(base::EscapeForHTML(value)) + L"</text>";
    };
    const std::wstring xml =
        L"<toast><visual><binding template='ToastGeneric'>" + text(title) +
        text(body) + text(origin) + L"</binding></visual>" +
        (silent ? L"<audio silent='true'/>" : L"") + L"</toast>";
    ComPtr<IInspectable> document;
    ComPtr<dom::IXmlDocumentIO> io;
    ComPtr<dom::IXmlDocument> parsed;
    ComPtr<toast_api::IToastNotificationFactory> factory;
    ComPtr<toast_api::IToastNotificationManagerStatics> manager;
    const auto document_class = ScopedHString::Create(RuntimeClass_Windows_Data_Xml_Dom_XmlDocument);
    if (FAILED(base::win::RoActivateInstance(document_class.get(), &document)) ||
        FAILED(document.As(&io)) ||
        FAILED(io->LoadXml(ScopedHString::Create(xml).get())) ||
        FAILED(document.As(&parsed)) ||
        !Factory(RuntimeClass_Windows_UI_Notifications_ToastNotification, factory) ||
        FAILED(factory->CreateToastNotification(parsed.Get(), &toast_)) ||
        !Factory(RuntimeClass_Windows_UI_Notifications_ToastNotificationManager, manager)) {
      return false;
    }
    // Setup's Start menu shortcut carries Ohm's identity. An isolated
    // launch never borrows that installed app's notification registration.
    app_ = ScopedHString::Create(base::Environment::Create()->HasVar("OHM_ISOLATED_SESSION")
                                    ? L"Ohm.Development"
                                    : L"Ohm");
    tag_ = ScopedHString::Create(base::UTF8ToWide(token.substr(0, 16)));
    ComPtr<toast_api::IToastNotification2> tagged;
    if (FAILED(toast_.As(&tagged)) ||
        FAILED(tagged->put_Group(Group().get())) ||
        FAILED(tagged->put_Tag(tag_.get()))) {
      return false;
    }
    ComPtr<toast_api::IToastNotificationManagerStatics2> manager2;
    if (SUCCEEDED(manager.As(&manager2))) manager2->get_History(&history_);
    toast_api::NotificationSetting setting;
    if (FAILED(manager->CreateToastNotifierWithId(app_.get(), &notifier_)) ||
        FAILED(notifier_->get_Setting(&setting)) || setting != toast_api::NotificationSetting_Enabled ||
        !Listen(std::move(finished))) {
      return false;
    }
    shown_ = SUCCEEDED(notifier_->Show(toast_.Get()));
    return shown_;
  }

  base::Value id;

 private:
  static base::win::ScopedHString Group() { return base::win::ScopedHString::Create(L"OhmWeb"); }

  template <typename Interface>
  static bool Factory(const wchar_t* name, Microsoft::WRL::ComPtr<Interface>& factory) {
    const auto id = base::win::ScopedHString::Create(name);
    return SUCCEEDED(base::win::RoGetActivationFactory(id.get(), IID_PPV_ARGS(&factory)));
  }

  bool Listen(Finished finished) {
    using namespace ABI::Windows::UI::Notifications;
    using ABI::Windows::Foundation::ITypedEventHandler;
    using Microsoft::WRL::Callback;
    const auto activate = Callback<ITypedEventHandler<ToastNotification*, IInspectable*>>(
        [finished](IToastNotification*, IInspectable*) { finished.Run(true); return S_OK; });
    const auto dismiss = Callback<ITypedEventHandler<ToastNotification*, ToastDismissedEventArgs*>>(
        [finished](IToastNotification*, IToastDismissedEventArgs* args) {
          ToastDismissalReason reason;
          if (!args || FAILED(args->get_Reason(&reason)) || reason != ToastDismissalReason_TimedOut)
            finished.Run(false);
          return S_OK;
        });
    const auto fail = Callback<ITypedEventHandler<ToastNotification*, ToastFailedEventArgs*>>(
        [finished](IToastNotification*, IToastFailedEventArgs*) { finished.Run(false); return S_OK; });
    EventRegistrationToken token{};
    if (FAILED(toast_->add_Activated(activate.Get(), &token))) return false;
    activated_ = token;
    if (FAILED(toast_->add_Dismissed(dismiss.Get(), &token))) return false;
    dismissed_ = token;
    if (FAILED(toast_->add_Failed(fail.Get(), &token))) return false;
    failed_ = token;
    return true;
  }

  Microsoft::WRL::ComPtr<toast_api::IToastNotification> toast_;
  Microsoft::WRL::ComPtr<toast_api::IToastNotifier> notifier_;
  Microsoft::WRL::ComPtr<toast_api::IToastNotificationHistory> history_;
  base::win::ScopedHString app_{nullptr};
  base::win::ScopedHString tag_{nullptr};
  bool shown_ = false;
  std::optional<EventRegistrationToken> activated_;
  std::optional<EventRegistrationToken> dismissed_;
  std::optional<EventRegistrationToken> failed_;
};

DesktopBridge::DesktopBridge() {
  DesktopHost::Get().AddBridge(this);
}

DesktopBridge::~DesktopBridge() {
  CancelPasswordFile(/*document_closing=*/true);
  web_toasts_.clear();
  CloseExtensionPopup();
  ObserveWidget(nullptr);
  DesktopHost::Get().RemoveBridge(this);
}

void DesktopBridge::OnJavascriptAllowed() {
  auto* contents = web_ui()->GetWebContents();
  Observe(contents);
  content::RenderFrameHost* frame = contents->GetPrimaryMainFrame();
  ObserveWidget(frame ? frame->GetRenderWidgetHost() : nullptr);
}

void DesktopBridge::PrimaryPageWillBeDeactivated(content::Page&) {
  // A reload can replace the document while keeping this WebUI alive.
  DisallowJavascript();
}

void DesktopBridge::OnJavascriptDisallowed() {
  Observe(nullptr);
  // Request IDs belong to the document that sent them and can recur on reload.
  weak_factory_.InvalidateWeakPtrs();
  CancelPasswordFile(/*document_closing=*/true);
  menu_.reset();
  fetches_.clear();
  ObserveWidget(nullptr);
  receives_addresses_ = false;
  receives_taskbar_commands_ = false;
  if (auto* frame = DesktopHost::Get().FrameFor(Window())) frame->SetMaximizeButtonBounds({});
  web_toasts_.clear();
  // An interface that loads again can't hear an answer it asked for before.
  DesktopHost::Get().ReleaseDownloadPrompts(this);
  DesktopHost::Get().AnswerLogin(this, {});
  DesktopHost::Get().ForgetExternalApplication(this);
}

void DesktopBridge::ObserveWidget(content::RenderWidgetHost* host) {
  if (observed_widget_ == host) return;
  if (observed_widget_) {
    observed_widget_->RemoveInputEventObserver(this);
    observed_widget_->RemoveObserver(this);
  }
  observed_widget_ = host;
  if (observed_widget_) {
    observed_widget_->AddInputEventObserver(this);
    observed_widget_->AddObserver(this);
  }
}

void DesktopBridge::RenderWidgetHostDestroyed(content::RenderWidgetHost* host) {
  if (host == observed_widget_) ObserveWidget(nullptr);
}

// The page hears a precision touchpad's scroll as wheel events without its
// phases, so it can't tell fingers that rest from fingers that lifted, nor
// the system's momentum from the fingers' own movement. Those the interface
// needs to follow a swipe between Spaces as the Mac's does, so they go to it
// beside the events. A wheel Chromium gave phases to on a timer has none of
// its own, and goes only as the page's event.
void DesktopBridge::OnInputEvent(const content::RenderWidgetHost& host,
                                 const blink::WebInputEvent& event,
                                 InputEventSource source) {
  DesktopHost::Get().ObserveLoginInput(this, event, source);
  if (event.GetType() != blink::WebInputEvent::Type::kMouseWheel || !IsJavascriptAllowed()) return;
  const auto& wheel = static_cast<const blink::WebMouseWheelEvent&>(event);
  if (wheel.has_synthetic_phase || wheel.delta_units != ui::ScrollGranularity::kScrollByPrecisePixel ||
      (wheel.phase == blink::WebMouseWheelEvent::kPhaseNone &&
       wheel.momentum_phase == blink::WebMouseWheelEvent::kPhaseNone)) {
    return;
  }
  const content::RenderWidgetHostView* view = host.GetView();
  const float scale = view && view->GetDeviceScaleFactor() > 0 ? view->GetDeviceScaleFactor() : 1.f;
  const gfx::PointF position = wheel.PositionInWidget();
  CallJavascriptFunction("ohmWheel", base::Value(static_cast<int>(wheel.phase)),
                         base::Value(static_cast<int>(wheel.momentum_phase)), base::Value(-wheel.delta_x / scale),
                         base::Value(-wheel.delta_y / scale), base::Value(position.x() / scale),
                         base::Value(position.y() / scale),
                         base::Value((wheel.TimeStamp() - base::TimeTicks()).InSecondsF()));
}

void DesktopBridge::LoginOffer(const std::string& page,
                               double zoom,
                               const std::string& redacted_json) {
  if (IsJavascriptAllowed()) {
    CallJavascriptFunction("ohmLoginOffer", base::Value(page), base::Value(zoom),
                           base::Value(redacted_json));
  }
}

void DesktopBridge::LoginKey(const std::string& action) {
  if (IsJavascriptAllowed()) {
    CallJavascriptFunction("ohmLoginKey", base::Value(action));
  }
}

void DesktopBridge::RegisterMessages() {
  web_ui()->RegisterMessageCallback("ohmKernel",
                                    base::BindRepeating(&DesktopBridge::OnCall, base::Unretained(this)));
}

void DesktopBridge::OnCall(const base::ListValue& arguments) {
  AllowJavascript();
  if (arguments.size() < 2 || !arguments[1].is_string()) return;
  const std::string& op = arguments[1].GetString();
  if (op == "finishExternalApplication") {
    const bool accepted = DesktopHost::Get().FinishExternalApplication(
        this, StringAt(arguments, 2), GURL(StringAt(arguments, 3)));
    Reply(arguments[0], Text(accepted ? "true" : "false"));
    return;
  }
  if (op == "downloadDestination") {
    ResolveDownloadDestination(arguments[0].Clone(), StringAt(arguments, 2), StringAt(arguments, 3),
                               StringAt(arguments, 4) == "1", StringAt(arguments, 5));
    return;
  }
  if (op == "openFiles" || op == "openFile") {
    OpenFiles(arguments[0].Clone(), StringAt(arguments, 2), StringAt(arguments, 3), op == "openFiles");
    return;
  }
  if (op == "saveFile") {
    SaveFile(arguments[0].Clone(), StringAt(arguments, 2), StringAt(arguments, 3), StringAt(arguments, 4),
             BytesAt(arguments, 5));
    return;
  }
  if (op == "chooseFolder") {
    ChooseFolder(arguments[0].Clone(), StringAt(arguments, 2), StringAt(arguments, 3));
    return;
  }
  if (op == "captureFailure") {
    int left = 0;
    int top = 0;
    int right = 0;
    int bottom = 0;
    if (!base::StringToInt(StringAt(arguments, 3), &left) ||
        !base::StringToInt(StringAt(arguments, 4), &top) ||
        !base::StringToInt(StringAt(arguments, 5), &right) ||
        !base::StringToInt(StringAt(arguments, 6), &bottom) ||
        left < 0 || top < 0 || right <= left || bottom <= top) {
      Reply(arguments[0], {OHM_INVALID_ARGUMENT, {}});
      return;
    }
    DesktopHost::Get().CaptureFailure(
        weak_factory_.GetWeakPtr(), StringAt(arguments, 2), gfx::Rect(left, top, right - left, bottom - top),
        base::BindOnce(
            [](base::WeakPtr<DesktopBridge> bridge, base::Value id, CoreReply reply) {
              if (bridge) bridge->Reply(id, reply);
            },
            weak_factory_.GetWeakPtr(), arguments[0].Clone()));
    return;
  }
  if (op == "readClipboardText") {
    ReadClipboardText(arguments[0].Clone());
    return;
  }
  static constexpr std::pair<std::string_view, ReaderModeAction> kReaderActions[] = {
      {"probeReaderMode", ReaderModeAction::kProbe},
      {"showReaderMode", ReaderModeAction::kShow},
      {"hideReaderMode", ReaderModeAction::kHide},
  };
  const auto* reader = std::ranges::find_if(kReaderActions, [&op](const auto& entry) {
    return entry.first == op;
  });
  if (reader != std::end(kReaderActions)) {
    DesktopHost::Get().RunReaderMode(
        this, reader->second, StringAt(arguments, 2), StringAt(arguments, 3),
        base::BindOnce(
            [](base::WeakPtr<DesktopBridge> bridge, base::Value id, base::Value result) {
              if (bridge) bridge->Reply(id, Text(base::WriteJson(result).value_or("null")));
            },
            weak_factory_.GetWeakPtr(), arguments[0].Clone()));
    return;
  }
  if (op == "importPasswords" || op == "exportPasswords") {
    BeginPasswordFile(arguments[0].Clone(), StringAt(arguments, 2), StringAt(arguments, 3),
                      op == "importPasswords");
    return;
  }
  if (op == "commitPasswordImport") {
    CommitPasswordImport(arguments[0].Clone(), StringAt(arguments, 2), StringAt(arguments, 3));
    return;
  }
  if (op == "comparePasswordImport") {
    ComparePasswordImport(arguments[0].Clone(), StringAt(arguments, 2), StringAt(arguments, 3));
    return;
  }
  if (op == "cancelPasswordImport") {
    if (password_file_phase_ == PasswordFilePhase::kIdle && !password_import_) {
      Reply(arguments[0], {OHM_OK, {}});
    } else {
      password_file_cancellations_.push_back(arguments[0].Clone());
      CancelPasswordFile();
    }
    return;
  }
  if (op == "managePasswords") {
    using enum PasswordAction;
    static constexpr std::pair<std::string_view, PasswordAction> kActions[] = {
        {"add", kAdd}, {"edit", kEdit}, {"reveal", kReveal}, {"copy", kCopy},
        {"notes", kNotes}, {"showCode", kShowCode}, {"remove", kRemove}, {"removeUnreadable", kRemoveUnreadable}, {"move", kMove},
    };
    const auto action = StringAt(arguments, 2);
    const auto* match = std::ranges::find_if(kActions, [&action](const auto& entry) {
      return entry.first == action;
    });
    if (match == std::end(kActions) || password_action_pending_ || password_file_phase_ != PasswordFilePhase::kIdle || password_import_) {
      Reply(arguments[0], {OHM_INVALID_ARGUMENT, {}});
      return;
    }
    password_action_pending_ = true;
    DesktopHost::Get().ManageLogins(
        this, match->second, StringAt(arguments, 3),
        base::BindOnce(
            [](base::WeakPtr<DesktopBridge> bridge, base::WeakPtr<DesktopBridge> requester,
               base::Value id, ohm_status_t status) {
              if (bridge) bridge->password_action_pending_ = false;
              if (requester) requester->Reply(id, {status, {}});
            },
            lifetime_factory_.GetWeakPtr(), weak_factory_.GetWeakPtr(), arguments[0].Clone()));
    return;
  }
  if (op == "updateReport") {
    UpdateReport(arguments[0].Clone());
    return;
  }
  if (op == "sessionRecovery") {
    SessionRecovery(arguments[0].Clone());
    return;
  }
  if (op == "checkFilterLists") {
    DesktopHost::Get().CheckFilterLists(base::BindOnce(
        [](base::WeakPtr<DesktopBridge> bridge, base::Value id, ohm_status_t status) {
          if (bridge) bridge->Reply(id, {status, {}});
        },
        weak_factory_.GetWeakPtr(), arguments[0].Clone()));
    return;
  }
  if (op == "fetchText") {
    FetchText(arguments[0].Clone(), StringAt(arguments, 2));
    return;
  }
  if (op == "showWebToast") {
    ShowWebToast(arguments[0].Clone(), arguments);
    return;
  }
  if (op == "closeWebToast") {
    FinishWebToast(StringAt(arguments, 2), false);
    Reply(arguments[0], {OHM_OK, {}});
    return;
  }
  if (op == "shownExtensionPopup") {
    Reply(arguments[0], Text(popup_contents_ ? popup_extension_ : std::string()));
    return;
  }
  if (op == "closeExtensionPopup") {
    CloseExtensionPopup();
    Reply(arguments[0], {OHM_OK, {}});
    return;
  }
  if (op == "runExtension") {
    double x = 0;
    double y = 0;
    double width = 0;
    double height = 0;
    base::StringToDouble(StringAt(arguments, 4), &x);
    base::StringToDouble(StringAt(arguments, 5), &y);
    base::StringToDouble(StringAt(arguments, 6), &width);
    base::StringToDouble(StringAt(arguments, 7), &height);
    Reply(arguments[0], RunExtension(StringAt(arguments, 2), StringAt(arguments, 3), StringAt(arguments, 8),
                                     gfx::Rect(base::ClampRound(x), base::ClampRound(y), base::ClampRound(width),
                                               base::ClampRound(height))));
    return;
  }
  if (op == "menu") {
    double x = 0;
    double y = 0;
    base::StringToDouble(StringAt(arguments, 3), &x);
    base::StringToDouble(StringAt(arguments, 4), &y);
    ShowMenu(arguments[0].Clone(), StringAt(arguments, 2), x, y);
    return;
  }
  if (op == "verifyOwner") {
    VerifyOwner(arguments[0].Clone(), StringAt(arguments, 2), StringAt(arguments, 3), StringAt(arguments, 4));
    return;
  }
  if (op == "defaultBrowser") {
    CheckDefaultBrowser(arguments[0].Clone());
    return;
  }
  if (op == "openDefaultApps") {
    OpenDefaultApps(arguments[0].Clone());
    return;
  }
  if (op == "updateSettings") {
    UpdateSettings(arguments[0].Clone());
    return;
  }
  if (op == "updateFeed") {
    UpdateFeed(arguments[0].Clone(), StringAt(arguments, 2));
    return;
  }
  if (op == "installUpdate") {
    InstallUpdate(arguments[0].Clone(), StringAt(arguments, 2), StringAt(arguments, 3), StringAt(arguments, 4));
    return;
  }
  Reply(arguments[0], Answer(op, arguments));
}

void DesktopBridge::CheckDefaultBrowser(base::Value id) {
  ohm::CheckDefaultBrowser(base::BindOnce(
      [](base::WeakPtr<DesktopBridge> bridge, base::Value id, DefaultBrowserState state) {
        if (!bridge) return;
        bridge->Reply(id, Text(base::WriteJson(base::DictValue().Set("state", DefaultBrowserStateName(state)))
                                   .value_or("{}")));
      },
      weak_factory_.GetWeakPtr(), std::move(id)));
}

void DesktopBridge::OpenDefaultApps(base::Value id) {
  OpenDefaultAppsSettings(base::BindOnce(
      [](base::WeakPtr<DesktopBridge> bridge, base::Value id, bool opened) {
        if (bridge) bridge->Reply(id, {opened ? OHM_OK : OHM_INVALID_ARGUMENT, {}});
      },
      weak_factory_.GetWeakPtr(), std::move(id)));
}

void DesktopBridge::UpdateSettings(base::Value id) {
  DesktopUpdates::Get().ReadSettings(base::BindOnce(
      [](base::WeakPtr<DesktopBridge> bridge, base::Value id, const std::optional<DesktopUpdates::Settings>& settings) {
        if (!bridge) return;
        if (!settings) {
          bridge->Reply(id, {OHM_INVALID_ARGUMENT, {}});
          return;
        }
        base::DictValue answer;
        answer.Set("version", settings->version);
        answer.Set("build", static_cast<double>(settings->build));
        answer.Set("channel", settings->channel);
        answer.Set("feedBase", settings->feed_base.spec());
        bridge->Reply(id, Text(base::WriteJson(answer).value_or("{}")));
      },
      weak_factory_.GetWeakPtr(), std::move(id)));
}

void DesktopBridge::UpdateFeed(base::Value id, const std::string& name) {
  DesktopUpdates::Get().FetchFeed(
      name, base::BindOnce(
                [](base::WeakPtr<DesktopBridge> bridge, base::Value id, std::optional<std::string> text) {
                  if (!bridge) return;
                  base::DictValue answer;
                  answer.Set("text", text ? base::Value(std::move(*text)) : base::Value());
                  bridge->Reply(id, Text(base::WriteJson(answer).value_or("{}")));
                },
                weak_factory_.GetWeakPtr(), std::move(id)));
}

void DesktopBridge::InstallUpdate(base::Value id,
                                  const std::string& url,
                                  const std::string& length,
                                  const std::string& signature) {
  int64_t bytes = 0;
  std::optional<std::vector<uint8_t>> decoded = base::Base64Decode(signature);
  auto answer = base::BindOnce(
      [](base::WeakPtr<DesktopBridge> bridge, base::Value id, DesktopUpdates::Outcome outcome) {
        if (!bridge) return;
        base::DictValue answer;
        if (outcome == DesktopUpdates::Outcome::kInstalling) {
          answer.Set("result", "installing");
        } else {
          answer.Set("result", "failed");
          answer.Set("reason", DesktopUpdates::OutcomeName(outcome));
        }
        bridge->Reply(id, Text(base::WriteJson(answer).value_or("{}")));
      },
      weak_factory_.GetWeakPtr(), std::move(id));
  if (!base::StringToInt64(length, &bytes) || !decoded) {
    std::move(answer).Run(DesktopUpdates::Outcome::kSignature);
    return;
  }
  DesktopUpdates::Get().Install(
      GURL(url), bytes, std::move(*decoded),
      base::BindRepeating(&DesktopBridge::UpdateProgress, weak_factory_.GetWeakPtr()), std::move(answer));
}

void DesktopBridge::UpdateProgress(int64_t received, int64_t total) {
  if (!IsJavascriptAllowed()) return;
  CallJavascriptFunction("ohmUpdateProgress", base::Value(static_cast<double>(received)),
                         base::Value(static_cast<double>(total)));
}

void DesktopBridge::VerifyOwner(base::Value id, std::string reason,
                                std::string space, std::string request) {
  auto& host = DesktopHost::Get();
  const bool unlocks_vault = !space.empty() || !request.empty();
  if (unlocks_vault) {
    const auto name = host.LoginUnlockName(Window(), space, request);
    if (!name) {
      AnswerOwner(std::move(id), "unavailable");
      return;
    }
    reason = "Unlock " + *name + " to use its passwords in Ohm.";
  }
  using ABI::Windows::Foundation::IAsyncOperation;
  using ABI::Windows::Security::Credentials::UI::UserConsentVerificationResult;
  // The prompt belongs to the window that asks, so it stands over it and the
  // window waits for it, as the Mac's sheet does.
  DesktopFrame* frame = host.FrameFor(Window());
  HWND window = frame && frame->widget() ? views::HWNDForWidget(frame->widget()) : nullptr;
  Microsoft::WRL::ComPtr<IUserConsentVerifierInterop> verifier;
  HRESULT result = window ? base::win::GetActivationFactory<
                                IUserConsentVerifierInterop,
                                RuntimeClass_Windows_Security_Credentials_UI_UserConsentVerifier>(&verifier)
                          : E_FAIL;
  Microsoft::WRL::ComPtr<IAsyncOperation<UserConsentVerificationResult>> verification;
  if (SUCCEEDED(result)) {
    result = verifier->RequestVerificationForWindowAsync(
        window, base::win::HStringReference(base::UTF8ToWide(reason).c_str()).Get(),
        __uuidof(IAsyncOperation<UserConsentVerificationResult>), &verification);
  }
  if (SUCCEEDED(result)) {
    base::WeakPtr<DesktopBridge> bridge = weak_factory_.GetWeakPtr();
    result = base::win::PostAsyncHandlers(
        verification.Get(),
        base::BindOnce(
            [](base::WeakPtr<DesktopBridge> bridge, base::Value id, bool unlocks_vault,
               std::string space, std::string request, UserConsentVerificationResult answer) {
              if (!bridge) return;
              using enum ABI::Windows::Security::Credentials::UI::UserConsentVerificationResult;
              switch (answer) {
                case UserConsentVerificationResult_Verified:
                  bridge->AnswerOwner(std::move(id),
                      !unlocks_vault || DesktopHost::Get().AttestLoginUnlock(bridge->Window(), space, request)
                          ? "verified" : "canceled");
                  return;
                case UserConsentVerificationResult_Canceled:
                case UserConsentVerificationResult_RetriesExhausted:
                  bridge->AnswerOwner(std::move(id), "canceled");
                  return;
                case UserConsentVerificationResult_DeviceBusy:
                  bridge->AnswerOwner(std::move(id), "busy");
                  return;
                default:
                  bridge->AnswerOwner(std::move(id), "unavailable");
              }
            },
            bridge, id.Clone(), unlocks_vault, std::move(space), std::move(request)),
        base::BindOnce(
            [](base::WeakPtr<DesktopBridge> bridge, base::Value id, HRESULT) {
              if (bridge) bridge->AnswerOwner(std::move(id), "unavailable");
            },
            bridge, id.Clone()));
  }
  if (FAILED(result)) AnswerOwner(std::move(id), "unavailable");
}

void DesktopBridge::AnswerOwner(base::Value id, std::string_view result) {
  base::DictValue answer;
  answer.Set("result", result);
  Reply(id, Text(base::WriteJson(answer).value_or("{}")));
}

void DesktopBridge::Reply(const base::Value& id, const CoreReply& reply) {
  if (!IsJavascriptAllowed()) return;
  CallJavascriptFunction("ohmKernelReply", id, base::Value(reply.status), base::Value(base::Base64Encode(reply.bytes)));
}

void DesktopBridge::ResolveDownloadDestination(base::Value id,
                                               const std::string& prompt,
                                               const std::string& suggested,
                                               bool asks,
                                               const std::string& directory) {
  if (!DesktopHost::Get().ClaimDownloadPrompt(prompt, this)) {
    Reply(id, Text("{\"taken\":true}"));
    return;
  }
  // The Space's own folder, when its download preferences name one, as an
  // absolute path; otherwise the device's Downloads folder.
  base::FilePath folder = base::FilePath::FromUTF8Unsafe(directory);
  if (!folder.IsAbsolute() || folder.ReferencesParent()) {
    folder = base::PathService::CheckedGet(chrome::DIR_DEFAULT_DOWNLOADS);
  }
  const base::FilePath path = folder.Append(SafeFilename(suggested));
  auto answer = base::BindOnce(&DesktopBridge::AnswerDownloadDestination, weak_factory_.GetWeakPtr(), std::move(id));
  if (asks) {
    FileDialog::SaveDownload(web_ui()->GetWebContents(), path, std::move(answer));
    return;
  }
  // The folder, under a name no file there has yet.
  base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
      base::BindOnce(
          [](const base::FilePath& path) {
            if (!base::CreateDirectory(path.DirName())) return base::FilePath();
            return base::GetUniquePath(path);
          },
          path),
      std::move(answer));
}

void DesktopBridge::AnswerDownloadDestination(base::Value id, base::FilePath path) {
  base::DictValue answer;
  if (path.empty()) {
    answer.Set("path", base::Value());
  } else {
    answer.Set("path", path.AsUTF8Unsafe());
  }
  Reply(id, Text(base::WriteJson(answer).value_or("{}")));
}

void DesktopBridge::OpenFiles(base::Value id, const std::string& title, const std::string& filters, bool multiple) {
  std::optional<ui::SelectFileDialog::FileTypeInfo> types = FileTypes(filters);
  if (!types) {
    Reply(id, {OHM_INVALID_ARGUMENT, {}});
    return;
  }
  FileDialog::Show(web_ui()->GetWebContents(),
                   multiple ? ui::SelectFileDialog::SELECT_OPEN_MULTI_FILE : ui::SelectFileDialog::SELECT_OPEN_FILE,
                   base::UTF8ToUTF16(title), base::FilePath(), std::move(types),
                   base::BindOnce(
                       [](base::WeakPtr<DesktopBridge> bridge, base::Value id, std::vector<base::FilePath> paths) {
                         if (!bridge) return;
                         base::ListValue urls;
                         for (const base::FilePath& path : paths) urls.Append(net::FilePathToFileURL(path).spec());
                         bridge->Reply(id, Text(base::WriteJson(base::DictValue().Set("urls", std::move(urls)))
                                                    .value_or("{}")));
                       },
                       weak_factory_.GetWeakPtr(), std::move(id)));
}

void DesktopBridge::BeginPasswordFile(base::Value id,
                                      const std::string& space_text,
                                      std::string selection,
                                      bool importing) {
  auto& host = DesktopHost::Get();
  uint64_t session = 0;
  auto* core = host.LoginFileAccess(this, &session, /*require_active=*/true);
  const auto space = ParseGuid(space_text);
  if (!core || !space || password_action_pending_ || password_file_phase_ != PasswordFilePhase::kIdle ||
      password_import_ || selection.size() > 512 * 1024) {
    Reply(id, {OHM_EMPTY, {}});
    return;
  }
  const auto target = core->LoginFileSpace(session, *space, importing);
  const auto details = base::JSONReader::ReadDict(base::as_string_view(base::span(target.bytes)), base::JSON_PARSE_RFC);
  const auto* profile_text = details ? details->FindString("profile") : nullptr;
  const auto profile = profile_text ? ParseGuid(*profile_text) : std::nullopt;
  const auto* name = details ? details->FindString("name") : nullptr;
  const auto* filename = details ? details->FindString("fileName") : nullptr;
  if (!profile || !name || !filename) {
    Reply(id, {OHM_EMPTY, {}});
    return;
  }

  password_file_phase_ = PasswordFilePhase::kWorking;
  password_file_request_ = std::move(id);
  if (importing) {
    ChoosePasswordFile(*space, *profile, *name, {}, true);
    return;
  }
  password_file_verification_ = VerifyPasswordFile(host.FrameFor(Window())->widget(),
      base::UTF8ToUTF16("Authenticate to export passwords from " + *name + "."),
      base::BindOnce(
          [](base::WeakPtr<DesktopBridge> bridge, engine::Guid space, engine::Guid profile,
             std::string filename, std::string selection, bool verified) {
            if (!bridge) return;
            uint64_t session = 0;
            if (!verified || !bridge->CurrentPasswordFile(space, profile, /*importing=*/false, &session)) {
              bridge->EndPasswordFile({OHM_EMPTY, {}});
              return;
            }
            bridge->ChoosePasswordFile(space, profile, std::move(filename), std::move(selection), false);
          },
          password_file_factory_.GetWeakPtr(), *space, *profile, *filename, std::move(selection)));
}

CoreLibrary* DesktopBridge::CurrentPasswordFile(const engine::Guid& space,
                                                const engine::Guid& profile,
                                                bool importing,
                                                uint64_t* session) {
  if (password_file_phase_ == PasswordFilePhase::kIdle) return nullptr;
  auto* core = DesktopHost::Get().LoginFileAccess(this, session, /*require_active=*/true);
  if (!core) return nullptr;
  const auto target = core->LoginFileSpace(*session, space, importing);
  const auto details = base::JSONReader::ReadDict(
      base::as_string_view(base::span(target.bytes)), base::JSON_PARSE_RFC);
  const auto* current = details ? details->FindString("profile") : nullptr;
  return current && ParseGuid(*current) == profile ? core : nullptr;
}

void DesktopBridge::ChoosePasswordFile(const engine::Guid& space,
                                       const engine::Guid& profile,
                                       std::string name,
                                       std::string selection,
                                       bool importing) {
  ui::SelectFileDialog::FileTypeInfo types;
  types.extensions.push_back({FILE_PATH_LITERAL("csv")});
  types.extension_description_overrides.push_back(u"Password CSV");
  const base::FilePath suggested = importing ? base::FilePath() :
      base::PathService::CheckedGet(chrome::DIR_DEFAULT_DOWNLOADS).Append(SafeFilename(name));
  password_file_phase_ = PasswordFilePhase::kPicking;
  FileDialog::Show(web_ui()->GetWebContents(),
      importing ? ui::SelectFileDialog::SELECT_OPEN_FILE : ui::SelectFileDialog::SELECT_SAVEAS_FILE,
      importing ? u"Import Passwords" : u"Export Passwords", suggested, std::move(types),
      base::BindOnce(
          [](base::WeakPtr<DesktopBridge> bridge, engine::Guid space, engine::Guid profile,
             std::string name, std::string selection, bool importing, std::vector<base::FilePath> paths) {
            if (!bridge) return;
            auto& host = DesktopHost::Get();
            uint64_t session = 0;
            const auto phase = std::exchange(bridge->password_file_phase_, PasswordFilePhase::kWorking);
            if (phase == PasswordFilePhase::kCancellingPicker ||
                paths.size() != 1 || !paths.front().IsAbsolute() || paths.front().ReferencesParent()) {
              bridge->EndPasswordFile({OHM_EMPTY, {}});
              return;
            }
            auto* core = bridge->CurrentPasswordFile(space, profile, importing, &session);
            if (!core) {
              bridge->EndPasswordFile({OHM_EMPTY, {}});
              return;
            }
            if (importing) {
              bridge->password_file_verification_ = VerifyPasswordFile(host.FrameFor(bridge->Window())->widget(),
                  base::UTF8ToUTF16("Authenticate to import passwords into " + name + "."),
                  base::BindOnce(
                      [](base::WeakPtr<DesktopBridge> bridge, engine::Guid space, engine::Guid profile,
                         base::FilePath path, bool verified) {
                        if (!bridge) return;
                        uint64_t session = 0;
                        if (!verified || !bridge->CurrentPasswordFile(space, profile, /*importing=*/true, &session)) {
                          bridge->EndPasswordFile({OHM_EMPTY, {}});
                          return;
                        }
                        auto worker = base::ThreadPool::CreateTaskRunner(
                            {base::MayBlock(), base::TaskPriority::USER_VISIBLE});
                        if (!bridge->password_file_tasks_.PostTaskAndReplyWithResult(
                            worker.get(), FROM_HERE, base::BindOnce(&ReadPasswordFile, std::move(path)),
                            base::BindOnce(
                                [](base::WeakPtr<DesktopBridge> bridge, engine::Guid space,
                                   engine::Guid profile, std::unique_ptr<PasswordFileContents> contents) {
                                  if (!bridge) return;
                                  uint64_t session = 0;
                                  auto* core = bridge->CurrentPasswordFile(space, profile, /*importing=*/true, &session);
                                  if (!core || !contents) {
                                    bridge->EndPasswordFile({core ? OHM_INTERNAL_ERROR : OHM_EMPTY, {}});
                                    return;
                                  }
                                  auto reply = core->PreviewLoginImport(session, space, profile, contents->data);
                                  const auto preview = base::JSONReader::ReadDict(
                                      base::as_string_view(base::span(reply.bytes)), base::JSON_PARSE_RFC);
                                  const auto* review_text = preview ? preview->FindString("id") : nullptr;
                                  const auto review = review_text ? ParseGuid(*review_text) : std::nullopt;
                                  if (review) {
                                    bridge->password_import_ = PasswordImport{space, *review};
                                  } else {
                                    core->CancelLoginImport(session);
                                  }
                                  bridge->EndPasswordFile(reply);
                                },
                                bridge, space, profile))) {
                          bridge->EndPasswordFile({OHM_INTERNAL_ERROR, {}});
                        }
                      },
                      bridge, space, profile, std::move(paths.front())));
              return;
            }
            auto contents = std::make_unique<PasswordFileContents>();
            const auto status = core->ExportLogins(session, space, profile, selection, contents.get(), &ReceivePasswordFile);
            if (status != OHM_OK) {
              bridge->EndPasswordFile({status, {}});
              return;
            }
            // The picker has approved this destination. From here through
            // atomic replacement, cancellation waits for the writer's result.
            bridge->password_file_phase_ = PasswordFilePhase::kWritingExport;
            if (!base::ThreadPool::PostTaskAndReplyWithResult(
                    FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE,
                                base::TaskShutdownBehavior::BLOCK_SHUTDOWN},
                    base::BindOnce(&WritePasswordFile, std::move(paths.front()), std::move(contents)),
                    base::BindOnce(
                        [](base::WeakPtr<DesktopBridge> bridge, bool saved) {
                          if (!bridge) return;
                          bridge->EndPasswordFile({saved ? OHM_OK : OHM_INTERNAL_ERROR, {}});
                        },
                        bridge))) {
              bridge->EndPasswordFile({OHM_INTERNAL_ERROR, {}});
            }
          },
          password_file_factory_.GetWeakPtr(), space, profile, std::move(name),
          std::move(selection), importing));
}

void DesktopBridge::ComparePasswordImport(base::Value id, const std::string& review_text,
                                          const std::string& account_text) {
  auto& host = DesktopHost::Get();
  uint64_t session = 0;
  auto* core = host.LoginFileAccess(this, &session, /*require_active=*/true);
  const auto review = ParseGuid(review_text);
  int account = 0;
  if (!core || !review || !password_import_ || password_import_->review != *review ||
      password_file_phase_ != PasswordFilePhase::kIdle || !base::StringToInt(account_text, &account) || account <= 0) {
    Reply(id, {OHM_EMPTY, {}});
    return;
  }
  password_file_phase_ = PasswordFilePhase::kWorking;
  password_file_request_ = std::move(id);
  password_import_panel_ = ShowImportPasswordComparison(
      host.FrameFor(Window())->widget(), core,
      base::BindRepeating(
          [](base::WeakPtr<DesktopBridge> bridge) {
            uint64_t session = 0;
            // The native modal owns focus while the comparison is on screen.
            if (bridge) DesktopHost::Get().LoginFileAccess(bridge.get(), &session, /*require_active=*/false);
            return session;
          },
          password_file_factory_.GetWeakPtr()),
      *review, account,
      base::BindOnce(
          [](base::WeakPtr<DesktopBridge> bridge, ohm_status_t status) {
            if (bridge) bridge->EndPasswordFile({status, {}});
          },
          password_file_factory_.GetWeakPtr()));
}

void DesktopBridge::CommitPasswordImport(base::Value id, const std::string& review_text, std::string rows) {
  auto& host = DesktopHost::Get();
  uint64_t session = 0;
  auto* core = host.LoginFileAccess(this, &session, /*require_active=*/true);
  const auto review = ParseGuid(review_text);
  if (!review || !password_import_ || password_import_->review != *review) {
    Reply(id, PasswordImportUnavailable());
    return;
  }
  if (!core || password_file_phase_ != PasswordFilePhase::kIdle || rows.size() > 512 * 1024) {
    Reply(id, {OHM_EMPTY, {}});
    return;
  }
  const auto target = core->LoginFileSpace(session, password_import_->space, /*importing=*/true);
  const auto details = base::JSONReader::ReadDict(base::as_string_view(base::span(target.bytes)), base::JSON_PARSE_RFC);
  const auto* name = details ? details->FindString("name") : nullptr;
  if (!name) {
    CancelPasswordFile();
    Reply(id, PasswordImportUnavailable());
    return;
  }
  password_file_phase_ = PasswordFilePhase::kWorking;
  password_file_request_ = std::move(id);
  password_file_verification_ = VerifyPasswordFile(host.FrameFor(Window())->widget(),
      base::UTF8ToUTF16("Authenticate to commit the password import into " + *name + "."),
      base::BindOnce(
          [](base::WeakPtr<DesktopBridge> bridge, engine::Guid review, std::string rows, bool verified) {
            if (!bridge) return;
            uint64_t session = 0;
            auto* core = DesktopHost::Get().LoginFileAccess(bridge.get(), &session, /*require_active=*/true);
            if (!verified || !core) {
              bridge->EndPasswordFile({OHM_EMPTY, {}});
              return;
            }
            auto result = core->CommitLoginImport(session, review, rows);
            core->CancelLoginImport(session);
            bridge->password_import_.reset();
            bridge->EndPasswordFile(result.status == OHM_EMPTY ? PasswordImportUnavailable() : result);
          },
          password_file_factory_.GetWeakPtr(), *review, std::move(rows)));
}

void DesktopBridge::CancelPasswordFile(bool document_closing) {
  if (password_file_phase_ == PasswordFilePhase::kIdle && !password_import_) return;
  if (document_closing) {
    password_file_request_.reset();
    password_file_cancellations_.clear();
  }
  if (password_file_phase_ == PasswordFilePhase::kWritingExport) return;
  if (password_file_phase_ == PasswordFilePhase::kPicking ||
      password_file_phase_ == PasswordFilePhase::kCancellingPicker) {
    password_file_phase_ = PasswordFilePhase::kCancellingPicker;
    return;
  }
  password_file_factory_.InvalidateWeakPtrs();
  password_file_tasks_.TryCancelAll();
  password_import_.reset();
  uint64_t session = 0;
  if (auto* core = DesktopHost::Get().LoginFileAccess(this, &session, /*require_active=*/false))
    core->CancelLoginImport(session);
  EndPasswordFile({OHM_EMPTY, {}});
}

void DesktopBridge::EndPasswordFile(const CoreReply& reply) {
  const auto phase = std::exchange(password_file_phase_, PasswordFilePhase::kIdle);
  const auto request = std::exchange(password_file_request_, std::nullopt);
  const auto cancellations = std::exchange(password_file_cancellations_, {});
  password_import_panel_.RunAndReset();
  password_file_verification_.RunAndReset();
  if (request) Reply(*request, reply);
  for (const auto& id : cancellations)
    Reply(id, {phase == PasswordFilePhase::kWritingExport ? OHM_EMPTY : OHM_OK, {}});
}


void DesktopBridge::SaveFile(base::Value id,
                             const std::string& suggested,
                             const std::string& description,
                             const std::string& extension,
                             std::vector<uint8_t> bytes) {
  const auto answer = [](base::WeakPtr<DesktopBridge> bridge, base::Value id, base::FilePath path, bool saved) {
    if (!bridge) return;
    base::DictValue answer;
    answer.Set("saved", saved);
    answer.Set("path", path.empty() ? base::Value() : base::Value(path.AsUTF8Unsafe()));
    bridge->Reply(id, Text(base::WriteJson(answer).value_or("{}")));
  };
  std::optional<ui::SelectFileDialog::FileTypeInfo> types;
  if (!extension.empty() && base::IsStringASCII(extension)) {
    types.emplace();
    types->extensions.push_back({base::UTF8ToWide(extension)});
    types->extension_description_overrides.push_back(base::UTF8ToUTF16(description));
  }
  const base::FilePath suggested_path =
      base::PathService::CheckedGet(chrome::DIR_DEFAULT_DOWNLOADS).Append(SafeFilename(suggested));
  FileDialog::Show(
      web_ui()->GetWebContents(), ui::SelectFileDialog::SELECT_SAVEAS_FILE, u"Save", suggested_path, std::move(types),
      base::BindOnce(
          [](decltype(answer) answer, base::WeakPtr<DesktopBridge> bridge, base::Value id,
             std::vector<uint8_t> bytes, std::vector<base::FilePath> paths) {
            if (paths.empty()) {
              answer(std::move(bridge), std::move(id), base::FilePath(), false);
              return;
            }
            // Written beside where it goes and moved into place, so a
            // failed write leaves any file already there as it was.
            const base::FilePath path = paths.front();
            base::ThreadPool::PostTaskAndReplyWithResult(
                FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
                base::BindOnce(&WriteWhole, path, std::move(bytes)),
                base::BindOnce(answer, std::move(bridge), std::move(id), path));
          },
          answer, weak_factory_.GetWeakPtr(), std::move(id), std::move(bytes)));
}

void DesktopBridge::ChooseFolder(base::Value id, const std::string& title, const std::string& start) {
  base::FilePath folder = base::FilePath::FromUTF8Unsafe(start);
  if (!folder.IsAbsolute()) folder = base::PathService::CheckedGet(chrome::DIR_DEFAULT_DOWNLOADS);
  FileDialog::Show(web_ui()->GetWebContents(), ui::SelectFileDialog::SELECT_FOLDER, base::UTF8ToUTF16(title), folder,
                   std::nullopt,
                   base::BindOnce(
                       [](base::WeakPtr<DesktopBridge> bridge, base::Value id, std::vector<base::FilePath> paths) {
                         if (!bridge) return;
                         base::DictValue answer;
                         answer.Set("path", paths.empty() ? base::Value() : base::Value(paths.front().AsUTF8Unsafe()));
                         bridge->Reply(id, Text(base::WriteJson(answer).value_or("{}")));
                       },
                       weak_factory_.GetWeakPtr(), std::move(id)));
}

void DesktopBridge::ReadClipboardText(base::Value id) {
  if (HasProtectedPasswordClipboard()) {
    Reply(id, Text("{\"text\":\"\"}"));
    return;
  }
  auto* clipboard = ui::Clipboard::GetForCurrentThread();
  const auto sequence = clipboard->GetSequenceNumber(ui::ClipboardBuffer::kCopyPaste);
  clipboard->ReadText(
      ui::ClipboardBuffer::kCopyPaste, /*data_dst=*/std::nullopt,
      base::BindOnce(
          [](base::WeakPtr<DesktopBridge> bridge, base::Value id,
             ui::ClipboardSequenceNumberToken sequence, std::u16string text) {
            if (!bridge) return;
            if (HasProtectedPasswordClipboard() ||
                ui::Clipboard::GetForCurrentThread()->GetSequenceNumber(ui::ClipboardBuffer::kCopyPaste) != sequence) {
              text.clear();
            }
            bridge->Reply(id, Text(base::WriteJson(base::DictValue().Set("text", base::UTF16ToUTF8(text)))
                                       .value_or("{}")));
          },
          weak_factory_.GetWeakPtr(), std::move(id), sequence));
}

void DesktopBridge::UpdateReport(base::Value id) {
  DesktopUpdates::Get().LastInstall(base::BindOnce(
      [](base::WeakPtr<DesktopBridge> bridge, base::Value id, const DesktopUpdates::InstallReport& report) {
        if (!bridge) return;
        using Result = DesktopUpdates::InstallReport::Result;
        base::DictValue answer;
        answer.Set("result", report.result == Result::kFailed      ? "failed"
                             : report.result == Result::kInstalled ? "installed"
                                                                   : "none");
        if (report.result == Result::kFailed) {
          answer.Set("fromVersion", report.from_version);
          answer.Set("log", report.log.empty() ? base::Value() : base::Value(report.log.AsUTF8Unsafe()));
        }
        bridge->Reply(id, Text(base::WriteJson(answer).value_or("{}")));
      },
      weak_factory_.GetWeakPtr(), std::move(id)));
}

void DesktopBridge::SessionRecovery(base::Value id) {
  base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_BLOCKING},
      base::BindOnce([] {
        const base::FilePath directory = SessionDirectory();
        base::File::Info info;
        base::DictValue answer;
        answer.Set("directory", directory.AsUTF8Unsafe());
        if (base::GetFileInfo(directory.Append(kRecoveryCheckpoint), &info) && !info.is_directory) {
          answer.Set("checkpoint", info.last_modified.InMillisecondsFSinceUnixEpochIgnoringNull());
        } else {
          answer.Set("checkpoint", base::Value());
        }
        return base::WriteJson(answer).value_or("{}");
      }),
      base::BindOnce(
          [](base::WeakPtr<DesktopBridge> bridge, base::Value id, std::string answer) {
            if (bridge) bridge->Reply(id, Text(answer));
          },
          weak_factory_.GetWeakPtr(), std::move(id)));
}

void DesktopBridge::ShowMenu(base::Value id, const std::string& items, double x, double y) {
  std::optional<base::ListValue> list = base::JSONReader::ReadList(items, base::JSON_PARSE_RFC);
  DesktopFrame* frame = DesktopHost::Get().FrameFor(Window());
  // One menu runs at a time; another asked for meanwhile answers nothing.
  if (!list || !frame || !frame->web_view() || menu_) {
    Reply(id, Text("null"));
    return;
  }
  // The interface's coordinates are its view's, in CSS pixels, which are
  // DIPs at the interface's zoom.
  gfx::Point point(base::ClampRound(x), base::ClampRound(y));
  views::View::ConvertPointToScreen(frame->web_view(), &point);
  menu_ = std::make_unique<InterfaceMenu>(
      *list, base::BindOnce(&DesktopBridge::AnswerMenu, weak_factory_.GetWeakPtr(), std::move(id)));
  menu_->Run(frame->widget(), point);
}

void DesktopBridge::AnswerMenu(base::Value id, std::optional<std::string> chosen) {
  Reply(id, Text(chosen ? base::WriteJson(base::Value(*chosen)).value_or("null") : "null"));
  // The menu goes once it has finished closing.
  base::SequencedTaskRunner::GetCurrentDefault()->DeleteSoon(FROM_HERE, std::move(menu_));
}

CoreReply DesktopBridge::RunExtension(const std::string& extension_id,
                                      const std::string& page_id,
                                      const std::string& profile_id,
                                      const gfx::Rect& anchor) {
  const auto answer = [](bool ran, bool popup = false, bool panel = false) {
    return Text(base::WriteJson(base::DictValue().Set("ran", ran).Set("popup", popup).Set("panel", panel))
                    .value_or("{}"));
  };
  EngineBinding& binding = EngineBinding::Get();
  // The binding names pages as the core's identities in capitals.
  EnginePage* page = binding.Find(base::ToUpperASCII(page_id));
  content::WebContents* contents = page ? page->web_contents() : nullptr;
  if (!page_id.empty() && !contents) return answer(false);
  const std::string profile_key = page ? page->profile() : base::ToUpperASCII(profile_id);
  Profile* profile = contents ? Profile::FromBrowserContext(contents->GetBrowserContext())
                              : binding.Profiles().Find(profile_key);
  if (!profile) return answer(false);
  const extensions::Extension* extension = EngineExtensions::Usable(profile, extension_id);
  if (!extension) return answer(false);
  extensions::ExtensionAction* action = extensions::ExtensionActionManager::Get(profile->GetOriginalProfile())->GetExtensionAction(*extension);
  // An extension whose files are gone would show Chromium's own error page
  // in its popup; it is unavailable instead, as on the Mac.
  if (!action || !binding.Extensions().For(profile, profile_key).IsAvailable(*extension, action)) {
    return answer(false);
  }
  if (!contents) {
    // With no page there is no tab to activate or grant to the extension.
    const auto pinned = binding.Extensions().Pinned(profile, profile_key);
    if (std::ranges::none_of(pinned.actions, [&](const auto& entry) {
          return entry.id == extension_id && entry.enabled && entry.has_popup;
        })) {
      return answer(false);
    }
    Browser* browser = binding.Browsers().ForWindow(profile_key, base::ToUpperASCII(Window()));
    if (!browser) return answer(false);
    const bool shown = ShowExtensionPopup(
        browser, *extension, action->GetPopupUrl(extensions::ExtensionAction::kDefaultTabId), anchor);
    return answer(shown, shown);
  }
  // The action runs for the page its Browser shows.
  if (!binding.Browsers().Activate(contents)) return answer(false);
  Browser* browser = binding.Browsers().Holding(contents);
  auto* runner = extensions::ExtensionActionRunner::GetForWebContents(contents);
  if (!browser || !runner) return answer(false);
  // Only the person's click on the extension's own button runs it, granting
  // the page to the extension for this visit, as Chromium's toolbar button does.
  const auto result = runner->RunAction(extension, /*grant_tab_permissions=*/true);
  if (result == extensions::ExtensionAction::ShowAction::kToggleSidePanel) {
    binding.RequestSidePanel(page->key(), extension_id, engine::SidePanelRequest::kToggle);
    return answer(true, false, true);
  }
  if (result != extensions::ExtensionAction::ShowAction::kShowPopup) return answer(true);
  const GURL popup_url = action->GetPopupUrl(sessions::SessionTabHelper::IdForTab(contents).id());
  return answer(true, ShowExtensionPopup(browser, *extension, popup_url, anchor));
}

bool DesktopBridge::ShowExtensionPopup(Browser* browser,
                                       const extensions::Extension& extension,
                                       const GURL& url,
                                       const gfx::Rect& anchor) {
  if (!url.is_valid()) return false;
  CloseExtensionPopup();
  views::View* anchor_view = PopupAnchor(anchor);
  if (!anchor_view) return false;
  auto host = extensions::ExtensionViewHostFactory::CreatePopupHost(extension, url, browser);
  if (!host) return false;
  popup_contents_ = host->host_contents()->GetWeakPtr();
  popup_extension_ = extension.id();
  ExtensionPopup::ShowPopup(browser, std::move(host), views::BubbleAnchor(anchor_view), views::BubbleBorder::TOP_LEFT,
                            PopupShowAction::kShow, base::DoNothing());
  return true;
}

void DesktopBridge::CloseExtensionPopup() {
  auto contents = std::move(popup_contents_);
  popup_extension_.clear();
  if (contents && contents->GetDelegate()) contents->GetDelegate()->CloseContents(contents.get());
}

views::View* DesktopBridge::PopupAnchor(const gfx::Rect& rect) {
  DesktopFrame* frame = DesktopHost::Get().FrameFor(Window());
  views::WebView* web_view = frame ? frame->web_view() : nullptr;
  if (!web_view) return nullptr;
  views::View* anchor = popup_anchor_.view();
  if (!anchor || anchor->parent() != web_view) {
    auto view = std::make_unique<views::View>();
    // It only marks a place: the page and the interface keep every event.
    view->SetCanProcessEventsWithinSubtree(false);
    anchor = web_view->AddChildView(std::move(view));
    popup_anchor_.SetView(anchor);
  }
  // The interface's CSS pixels are its view's DIPs at the interface's zoom.
  anchor->SetBoundsRect(rect);
  return anchor;
}

void DesktopBridge::ShowWebToast(base::Value id, const base::ListValue& arguments) {
  constexpr size_t kMaximumToasts = 256;
  const std::string token = StringAt(arguments, 2);
  if (!base::Uuid::ParseCaseInsensitive(token).is_valid() ||
      web_toasts_.contains(token) || web_toasts_.size() >= kMaximumToasts) {
    Reply(id, Text("false"));
    return;
  }
  auto toast = std::make_unique<WebToast>(std::move(id));
  auto finished = base::BindPostTask(
      base::SequencedTaskRunner::GetCurrentDefault(),
      base::BindRepeating(&DesktopBridge::FinishWebToast, weak_factory_.GetWeakPtr(), token));
  if (!toast->Show(token, StringAt(arguments, 3), StringAt(arguments, 4), StringAt(arguments, 5),
                   StringAt(arguments, 6) == "true", std::move(finished))) {
    Reply(toast->id, Text("false"));
    return;
  }
  web_toasts_.emplace(token, std::move(toast));
}

void DesktopBridge::FinishWebToast(const std::string& token, bool clicked) {
  auto toast = web_toasts_.extract(token);
  if (!toast.empty()) Reply(toast.mapped()->id, Text(clicked ? "true" : "false"));
}

DesktopBridge::Fetch::Fetch() = default;
DesktopBridge::Fetch::Fetch(Fetch&&) = default;
DesktopBridge::Fetch& DesktopBridge::Fetch::operator=(Fetch&&) = default;
DesktopBridge::Fetch::~Fetch() = default;

void DesktopBridge::FetchText(base::Value id, const std::string& address) {
  const GURL url(address);
  if (!url.is_valid() || !url.SchemeIs(url::kHttpsScheme)) {
    Reply(id, {OHM_INVALID_ARGUMENT, {}});
    return;
  }
  auto request = std::make_unique<network::ResourceRequest>();
  request->url = url;
  request->credentials_mode = network::mojom::CredentialsMode::kOmit;
  request->load_flags = net::LOAD_DISABLE_CACHE;
  const int fetch = next_fetch_++;
  Fetch& entry = fetches_[fetch];
  entry.id = std::move(id);
  entry.loader = network::SimpleURLLoader::Create(std::move(request), kSearchSuggestionsAnnotation);
  entry.loader->SetOnRedirectCallback(
      base::BindRepeating(&DesktopBridge::FetchRedirected, weak_factory_.GetWeakPtr(), fetch));
  entry.loader->DownloadToTempFile(g_browser_process->shared_url_loader_factory().get(),
                                   base::BindOnce(&DesktopBridge::FetchDownloaded, weak_factory_.GetWeakPtr(), fetch),
                                   kMaximumFetchBytes);
}

// No one on the network may change what arrives on its way, so a redirect
// away from https ends the fetch. Deleting the loader here is allowed.
void DesktopBridge::FetchRedirected(int fetch,
                                    const GURL&,
                                    const net::RedirectInfo& redirect,
                                    const network::mojom::URLResponseHead&,
                                    std::vector<std::string>*) {
  if (!redirect.new_url.SchemeIs(url::kHttpsScheme)) AnswerFetch(fetch, std::nullopt);
}

void DesktopBridge::FetchDownloaded(int fetch, base::FilePath file) {
  if (file.empty()) {
    AnswerFetch(fetch, std::nullopt);
    return;
  }
  base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
      base::BindOnce(
          [](const base::FilePath& file) -> std::optional<std::string> {
            std::string text;
            const bool read = base::ReadFileToString(file, &text);
            base::DeleteFile(file);
            if (!read) return std::nullopt;
            return text;
          },
          file),
      base::BindOnce(&DesktopBridge::AnswerFetch, weak_factory_.GetWeakPtr(), fetch));
}

void DesktopBridge::AnswerFetch(int fetch, std::optional<std::string> text) {
  auto found = fetches_.find(fetch);
  if (found == fetches_.end()) return;
  Fetch done = std::move(found->second);
  fetches_.erase(found);
  const network::mojom::URLResponseHead* head = done.loader->ResponseInfo();
  const net::HttpResponseHeaders* headers = head ? head->headers.get() : nullptr;
  const int status = headers ? headers->response_code() : 0;
  base::DictValue answer;
  answer.Set("status", status);
  answer.Set("tooLarge", done.loader->NetError() == net::ERR_INSUFFICIENT_RESOURCES);
  // Only a successful response's body is the answer, and only as UTF-8.
  if (text && status >= 200 && status < 300 && base::IsStringUTF8AllowingNoncharacters(*text)) {
    answer.Set("text", std::move(*text));
  } else {
    answer.Set("text", base::Value());
  }
  const auto header = [headers](std::string_view name) {
    std::optional<std::string> value = headers ? headers->GetNormalizedHeader(name) : std::nullopt;
    return value ? base::Value(std::move(*value)) : base::Value();
  };
  answer.Set("entityTag", header("ETag"));
  answer.Set("lastModified", header("Last-Modified"));
  Reply(done.id, Text(base::WriteJson(answer).value_or("{}")));
}

CoreReply DesktopBridge::Answer(const std::string& op, const base::ListValue& arguments) {
  DesktopHost& host = DesktopHost::Get();
  if (op == "hello") {
    base::DictValue hello;
    hello.Set("window", Window());
    hello.Set("userData", base::PathService::CheckedGet(chrome::DIR_USER_DATA).AsUTF8Unsafe());
    // A precision touchpad's phases arrive as ohmWheel, so the interface
    // follows its swipes by them rather than by the page's wheel events.
    hello.Set("wheelPhases", true);
    if (DesktopFrame* frame = host.FrameFor(Window())) {
      hello.Set("passwordManagement", frame->kind() == WindowKind::kBrowser && host.LoginManagementEnabled());
      hello.Set("passwordFiles", frame->kind() == WindowKind::kBrowser && host.LoginFilesEnabled());
      hello.Set("addresses", frame->kind() == WindowKind::kBrowser && host.AddressesEnabled());
      hello.Set("paymentCards", frame->kind() == WindowKind::kBrowser && host.CardsEnabled());
      hello.Set("frame", frame->State());
      hello.Set("launch", frame->launches());
      hello.Set("defersBrowser", frame->defers_browser());
      hello.Set("kind", WindowKindName(frame->kind()));
      if (frame->kind() == WindowKind::kQuick) hello.Set("quick", frame->quick_request());
      if (frame->kind() == WindowKind::kBlank) {
        hello.Set("blank", base::DictValue()
                               .Set("spaceId", frame->borrowed_space())
                               .Set("profileId", frame->borrowed_profile()));
      }
    }
    return Text(base::WriteJson(hello).value_or("{}"));
  }
  if (op == "maximizeButtonBounds") {
    auto* frame = host.FrameFor(Window());
    if (!frame || frame->finishing()) return {OHM_INVALID_ARGUMENT, {}};
    if (arguments.size() == 2) {
      frame->SetMaximizeButtonBounds({});
      return {OHM_OK, {}};
    }
    double x, y, width, height;
    if (arguments.size() != 6 || !base::StringToDouble(StringAt(arguments, 2), &x) ||
        !base::StringToDouble(StringAt(arguments, 3), &y) ||
        !base::StringToDouble(StringAt(arguments, 4), &width) ||
        !base::StringToDouble(StringAt(arguments, 5), &height) ||
        !std::isfinite(x) || !std::isfinite(y) || !std::isfinite(width) || !std::isfinite(height) ||
        x < 0 || y < 0 || width <= 0 || height <= 0) {
      return {OHM_INVALID_ARGUMENT, {}};
    }
    const gfx::Rect bounds(base::ClampRound(x), base::ClampRound(y),
                           base::ClampRound(width), base::ClampRound(height));
    frame->SetMaximizeButtonBounds(bounds);
    return {OHM_OK, {}};
  }
  if (op == "taskbarProgress") {
    auto* frame = host.FrameFor(Window());
    const auto transferring = StringAt(arguments, 2);
    const auto fraction = StringAt(arguments, 3);
    double progress = 0;
    if (!frame || frame->finishing() || (transferring != "0" && transferring != "1") ||
        (!fraction.empty() && (!base::StringToDouble(fraction, &progress) || !std::isfinite(progress)))) {
      return {OHM_INVALID_ARGUMENT, {}};
    }
    frame->SetDownloadProgress(transferring == "1", fraction.empty()
        ? std::nullopt : std::optional(base::ClampRound(std::clamp(progress, 0.0, 1.0) * 100)));
    return {OHM_OK, {}};
  }
  if (op == "taskbarCommands") {
    auto* frame = host.FrameFor(Window());
    auto choices = base::JSONReader::ReadList(StringAt(arguments, 2), base::JSON_PARSE_RFC);
    if (!frame || frame->finishing() || frame->kind() != WindowKind::kBrowser ||
        !choices || !host.OfferJumpTasks(*choices)) {
      return {OHM_INVALID_ARGUMENT, {}};
    }
    receives_taskbar_commands_ = true;
    host.DeliverJumpTasks();
    return {OHM_OK, {}};
  }
  if (op == "windowOpens") {
    DesktopFrame* frame = host.FrameFor(Window());
    if (!frame || frame->finishing() || frame->kind() != WindowKind::kPrivate)
      return {OHM_INVALID_ARGUMENT, {}};
    receives_addresses_ = true;
    base::ListValue urls;
    for (std::string& url : frame->TakeOpens()) urls.Append(std::move(url));
    return Text(base::WriteJson(base::DictValue().Set("urls", std::move(urls))).value_or("{}"));
  }
  if (op == "shortcuts") {
    std::optional<base::ListValue> list = base::JSONReader::ReadList(StringAt(arguments, 2), base::JSON_PARSE_RFC);
    if (!list) return {OHM_INVALID_ARGUMENT, {}};
    std::vector<Shortcut> shortcuts;
    for (const base::Value& entry : *list) {
      const base::DictValue* fields = entry.GetIfDict();
      const std::string* command = fields ? fields->FindString("command") : nullptr;
      const std::optional<int> key = fields ? fields->FindInt("key") : std::nullopt;
      if (!command || !key) return {OHM_INVALID_ARGUMENT, {}};
      const auto flag = [fields](const char* name) { return fields->FindBool(name).value_or(false); };
      shortcuts.push_back({*command, *key, flag("control"), flag("shift"), flag("alt"), flag("beforePage"),
                           flag("secondPress"), flag("yieldsToText")});
    }
    shortcuts_ = std::move(shortcuts);
    return {OHM_OK, {}};
  }
  if (op == "placements") {
    std::optional<base::DictValue> placements = base::JSONReader::ReadDict(StringAt(arguments, 2), base::JSON_PARSE_RFC);
    if (!placements) return {OHM_INVALID_ARGUMENT, {}};
    std::map<std::string, std::string> spaces;
    for (const auto [profile, space] : *placements) {
      if (space.is_string()) spaces.emplace(base::ToUpperASCII(profile), base::ToUpperASCII(space.GetString()));
    }
    spaces_by_profile_ = std::move(spaces);
    return {OHM_OK, {}};
  }
  if (op == "create") return host.Create(BytesAt(arguments, 2), BytesAt(arguments, 3));
  if (op == "dispatch") return host.Dispatch(this, BytesAt(arguments, 2));
  if (op == "handoffPage") {
    return host.HandoffPage(this, StringAt(arguments, 2), StringAt(arguments, 3), StringAt(arguments, 4));
  }
  if (op == "query") return host.Query(BytesAt(arguments, 2));
  if (op == "registerEngine") return host.RegisterEngine(BytesAt(arguments, 2), BytesAt(arguments, 3));
  if (op == "request") return host.Request(this, BytesAt(arguments, 2));
  if (op == "installPageBridge") {
    return host.InstallPageBridge(this, StringAt(arguments, 2), StringAt(arguments, 3));
  }
  if (op == "applyPageCosmetics") {
    return host.ApplyPageCosmetics(this, StringAt(arguments, 2), StringAt(arguments, 3), StringAt(arguments, 4));
  }
  if (op == "pickPageElement") {
    return host.PickPageElement(this, StringAt(arguments, 2), StringAt(arguments, 3),
                                StringAt(arguments, 4), StringAt(arguments, 5));
  }
  if (op == "listPasswords") {
    return host.ListLogins(this, StringAt(arguments, 2), StringAt(arguments, 3));
  }
  if (op == "answerLogin") {
    return host.AnswerLogin(this, StringAt(arguments, 2));
  }
  if (op == "manageAddresses") return host.ManageAddresses(this);
  if (op == "managePaymentCards") return host.ManageCards(this);
  if (op == "embed") return Text(host.EmbedPage(this, StringAt(arguments, 2)));
  if (op == "inspectorSurface") return Text(host.InspectorSurface(this, StringAt(arguments, 2)));
  if (op == "sidePanelForPage") {
    return Text(base::WriteJson(host.SidePanelForPage(this, StringAt(arguments, 2))).value_or("null"));
  }
  if (op == "openSidePanel") {
    return Text(host.OpenSidePanel(this, StringAt(arguments, 2), StringAt(arguments, 3)) ? "true" : "false");
  }
  if (op == "closeSidePanel") {
    host.CloseSidePanel(this, StringAt(arguments, 2), StringAt(arguments, 3));
    return {OHM_OK, {}};
  }
  if (op == "configurePageSpelling") {
    const auto enabled = arguments.size() > 2 ? arguments[2].GetIfBool() : std::nullopt;
    if (!enabled.has_value()) return {OHM_INVALID_ARGUMENT, {}};
    host.ConfigurePageSpelling(*enabled);
    return {OHM_OK, {}};
  }
  if (op == "pageZoom") {
    const auto factor = host.ObservePageZoom(StringAt(arguments, 2));
    return Text(factor ? base::NumberToString(*factor) : "null");
  }
  if (op == "launchOpens") return Text(base::WriteJson(host.TakeLaunchOpens(this)).value_or("{}"));
  if (op == "pageMenu") {
    int token = 0;
    if (!base::StringToInt(StringAt(arguments, 2), &token)) return {OHM_INVALID_ARGUMENT, {}};
    return {AnswerPageMenu(this, token, StringAt(arguments, 3)) ? OHM_OK : OHM_INVALID_ARGUMENT, {}};
  }
  if (op == "editPage") {
    // The Edit menu's commands, which act in the page as its own keys do.
    using Edit = void (content::WebContents::*)();
    static constexpr std::pair<std::string_view, Edit> kEdits[] = {
        {"undo", &content::WebContents::Undo},
        {"redo", &content::WebContents::Redo},
        {"cut", &content::WebContents::Cut},
        {"copy", &content::WebContents::Copy},
        {"paste", &content::WebContents::Paste},
        {"pasteAsPlainText", &content::WebContents::PasteAndMatchStyle},
        {"delete", &content::WebContents::Delete},
        {"selectAll", &content::WebContents::SelectAll},
    };
    const std::string command = StringAt(arguments, 2);
    const auto* edit = std::ranges::find_if(kEdits, [&command](const auto& entry) { return entry.first == command; });
    content::WebContents* contents = host.PageShownBy(this, StringAt(arguments, 3));
    if (edit == std::end(kEdits) || !contents) return {OHM_INVALID_ARGUMENT, {}};
    if ((edit->second == &content::WebContents::Cut ||
         edit->second == &content::WebContents::Copy) && host.HasFilledLogin(*contents)) {
      return {OHM_INVALID_ARGUMENT, {}};
    }
    (contents->*(edit->second))();
    return {OHM_OK, {}};
  }
  if (op == "copy") {
    // Text the interface copies: an address Super Copy made (the core's
    // LinkToCopy), or an answer such as the palette's calculator gives.
    ui::ScopedClipboardWriter(ui::ClipboardBuffer::kCopyPaste).WriteText(base::UTF8ToUTF16(StringAt(arguments, 2)));
    return {OHM_OK, {}};
  }
  if (op == "printPage") {
    // Chromium prints the page itself, through print preview, so a document
    // that runs no script, such as a saved archive, and the PDF viewer print
    // too.
    content::WebContents* contents = host.PageShownBy(this, StringAt(arguments, 2));
    if (!contents) return {OHM_INVALID_ARGUMENT, {}};
    const bool preview_disabled = Profile::FromBrowserContext(contents->GetBrowserContext())
                                      ->GetPrefs()
                                      ->GetBoolean(prefs::kPrintPreviewDisabled);
    return {printing::StartPrint(contents, preview_disabled, /*has_selection=*/false) ? OHM_OK : OHM_INVALID_ARGUMENT,
            {}};
  }
  if (op == "quit") {
    // The core approved the quit: every window closes with the others.
    host.Quit(CloseReason::kQuit);
    return {OHM_OK, {}};
  }
  if (op == "restoreSession") return host.RestoreSession(BytesAt(arguments, 2), BytesAt(arguments, 3));
  if (op == "showSavedFiles") {
    platform_util::OpenItem(host.interface_profile(), SessionDirectory(), platform_util::OPEN_FOLDER,
                            base::DoNothing());
    return {OHM_OK, {}};
  }
  if (op == "certificate") {
    // A page's certificate chain, leaf first, as its engine answered it
    // (PageCertificates), in the system's own certificate dialog over this
    // window, as the Mac shows its certificate panel.
    std::vector<std::string> certificates;
    for (size_t index = 2; index < arguments.size(); ++index) {
      const std::vector<uint8_t> der = BytesAt(arguments, index);
      if (der.empty()) return {OHM_INVALID_ARGUMENT, {}};
      certificates.emplace_back(der.begin(), der.end());
    }
    const std::vector<std::string_view> chain(certificates.begin(), certificates.end());
    scoped_refptr<net::X509Certificate> certificate =
        chain.empty() ? nullptr : net::X509Certificate::CreateFromDERCertChain(chain);
    content::WebContents* contents = web_ui()->GetWebContents();
    if (!certificate || !contents) return {OHM_INVALID_ARGUMENT, {}};
    ShowCertificateViewerForClientAuth(contents, contents->GetTopLevelNativeWindow(), certificate.get());
    return {OHM_OK, {}};
  }
#if BUILDFLAG(IS_WIN)
  if (op == "share") {
    content::WebContents* contents = web_ui()->GetWebContents();
    const std::string title = StringAt(arguments, 2);
    const std::string text = StringAt(arguments, 3);
    const std::string address = StringAt(arguments, 4);
    const GURL url(address);
    const auto files = base::JSONReader::ReadList(StringAt(arguments, 5),
                                                 base::JSON_PARSE_RFC);
    if (!host.FrameForContents(contents) || !files ||
        (!address.empty() && !url.is_valid()) ||
        (text.empty() && address.empty() && files->empty())) {
      return {OHM_INVALID_ARGUMENT, {}};
    }
    std::vector<base::FilePath> paths;
    for (const base::Value& file : *files) {
      const std::string* destination = file.GetIfString();
      base::FilePath path = destination ? DownloadPath(*destination)
                                        : base::FilePath();
      if (path.empty()) return {OHM_INVALID_ARGUMENT, {}};
      paths.push_back(std::move(path));
    }
    auto sharing =
        std::make_unique<webshare::ShareOperation>(title, text, url, contents);
    auto* operation = sharing.get();
    operation->RunWithPaths(
        std::move(paths),
        base::BindOnce(
            [](std::unique_ptr<webshare::ShareOperation> ownership,
               blink::mojom::ShareError result) {
              VLOG(1) << "Windows share result: " << static_cast<int>(result);
            },
            std::move(sharing)));
    return {OHM_OK, {}};
  }
#endif
  if (op == "openDownload" || op == "showDownload") {
    const base::FilePath path = DownloadPath(StringAt(arguments, 2));
    if (path.empty()) return {OHM_INVALID_ARGUMENT, {}};
    if (op == "openDownload") {
      platform_util::OpenItem(host.interface_profile(), path, platform_util::OPEN_FILE, base::DoNothing());
    } else {
      platform_util::ShowItemInFolder(host.interface_profile(), path);
    }
    return {OHM_OK, {}};
  }
  if (op == "window") {
    DesktopFrame* frame = host.FrameFor(Window());
    const std::string action = StringAt(arguments, 2);
    // The saved window a launch reopens, by the identity the core keeps.
    const std::string saved = base::ToUpperASCII(StringAt(arguments, 3));
    const bool names_free_window = base::Uuid::ParseCaseInsensitive(saved).is_valid() && !host.FrameFor(saved);
    if (action == "new") {
      host.OpenWindow();
    } else if (action == "blank") {
      const std::string space = StringAt(arguments, 3);
      const std::string profile = StringAt(arguments, 4);
      if (!frame || frame->kind() == WindowKind::kPrivate ||
          !base::Uuid::ParseCaseInsensitive(space).is_valid() ||
          !base::Uuid::ParseCaseInsensitive(profile).is_valid()) {
        return {OHM_INVALID_ARGUMENT, {}};
      }
      host.OpenBlankWindow(space, profile);
    } else if (frame && (action == "locateTabDrop" || action == "openTabDrop")) {
      const bool opens = action == "openTabDrop";
      const size_t point_index = opens ? 5 : 3;
      const auto read_point = [&arguments](size_t index) -> std::optional<gfx::Point> {
        int x, y;
        if (!base::StringToInt(StringAt(arguments, index), &x) ||
            !base::StringToInt(StringAt(arguments, index + 1), &y) ||
            x < -65536 || x > 65536 || y < -65536 || y > 65536) {
          return std::nullopt;
        }
        return gfx::Point(x, y);
      };
      const auto point = read_point(point_index);
      if (!point || frame->finishing()) return {OHM_INVALID_ARGUMENT, {}};
      DesktopFrame* target = nullptr;
      if (opens) {
        const auto anchor = read_point(point_index + 2);
        const std::string space = StringAt(arguments, 3);
        const std::string profile = StringAt(arguments, 4);
        if (!anchor || !base::Uuid::ParseCaseInsensitive(space).is_valid() ||
            !base::Uuid::ParseCaseInsensitive(profile).is_valid()) {
          return {OHM_INVALID_ARGUMENT, {}};
        }
        target = host.OpenTabDropWindow(*frame, space, profile, *point, *anchor);
        if (!target) return {OHM_INVALID_ARGUMENT, {}};
      } else {
        auto location = host.LocateTabDrop(*frame, *point);
        if (!location) return {OHM_INVALID_ARGUMENT, {}};
        target = *location;
      }
      base::DictValue answer;
      if (target) answer.Set("window", target->window());
      return Text(base::WriteJson(answer).value_or("{}"));
    } else if (frame && action == "windowMaterial") {
      const std::string material = StringAt(arguments, 3);
      const std::string tone = StringAt(arguments, 4);
      if ((material != "acrylic" && material != "mica") || (tone != "dark" && tone != "light"))
        return {OHM_INVALID_ARGUMENT, {}};
      frame->SetWindowMaterial(material == "acrylic" ? WindowMaterial::kAcrylic : WindowMaterial::kMica,
                               tone == "dark");
    } else if (frame && action == "linkPullPreference") {
      frame->SetLinkPullPreference(StringAt(arguments, 3) == "true");
    } else if (frame && action == "discardTabDrop") {
      auto* target = host.FrameFor(saved);
      if (!target || target->tab_drop_source() != frame->window())
        return {OHM_INVALID_ARGUMENT, {}};
      target->Finish();
    } else if (action == "private") {
      const std::string url = StringAt(arguments, 3);
      host.OpenPrivateWindow(url.empty() ? std::nullopt : std::make_optional(url));
    } else if (action == "quick") {
      // What the Quick Window shows is its interface's to read; the shell
      // only keeps it, as JSON.
      std::string request = StringAt(arguments, 3);
      if (!base::JSONReader::ReadDict(request, base::JSON_PARSE_RFC)) return {OHM_INVALID_ARGUMENT, {}};
      DesktopFrame* quick = host.OpenQuickWindow(std::move(request), frame, StringAt(arguments, 4) == "app");
      return Text(base::WriteJson(base::DictValue().Set("window", quick->window())).value_or("{}"));
    } else if (frame && action == "browserStack") {
      return Text(base::WriteJson(base::DictValue().Set("stack", host.WindowStack())).value_or("{}"));
    } else if (frame && frame->defers_browser() && action == "deferredLaunch") {
      return Text(base::WriteJson(host.DeferredLaunchRequests()).value_or("{}"));
    } else if (frame && frame->defers_browser() && action == "finishDeferredLaunch") {
      host.FinishDeferredLaunch(frame);
    } else if (frame && frame->defers_browser() && action == "showDeferredBrowser") {
      host.ShowDeferredBrowser(frame);
    } else if (action == "open" && names_free_window) {
      host.OpenWindow(saved, /*activates=*/false);
    } else if (frame && action == "adopt" && names_free_window && frame->launches()) {
      frame->Adopt(saved);
    } else if (action == "focus") {
      // With no explicit target, bring this live interface's own frame forward.
      DesktopFrame* target = saved.empty() ? frame : host.FrameFor(saved);
      if (!target || target->finishing()) return {OHM_INVALID_ARGUMENT, {}};
      target->set_tab_drop_source({});
      host.BringForward(target);
    } else if (frame && action == "minimize") {
      frame->widget()->Minimize();
    } else if (frame && action == "maximize") {
      frame->widget()->IsMaximized() ? frame->widget()->Restore() : frame->widget()->Maximize();
    } else if (frame && action == "close") {
      // The interface told the core; the window goes. A Quick Window another
      // app's link opened, closed while the person is still in it, gives that
      // app the focus back, as the interface says.
      const std::optional<base::DictValue> options =
          base::JSONReader::ReadDict(StringAt(arguments, 3), base::JSON_PARSE_RFC);
      const bool returns_focus =
          frame->kind() == WindowKind::kQuick && options && options->FindBool("returnFocus").value_or(false);
      // The private window names the profiles of its Spaces.
      const base::ListValue* profiles = options ? options->FindList("releasesProfiles") : nullptr;
      if (frame->kind() == WindowKind::kPrivate && profiles) {
        std::vector<std::string> released;
        for (const base::Value& profile : *profiles) {
          if (profile.is_string()) released.push_back(profile.GetString());
        }
        frame->set_released_profiles(std::move(released));
      }
      frame->Finish();
      if (returns_focus) frame->ReturnFocus();
    } else if (frame && action == "requestClose") {
      frame->widget()->Close();
    } else if (frame && action == "holdClose") {
      // The interface asks the person before it answers the close, and
      // holds it again while it still asks.
      frame->HoldClose();
    } else if (frame && action == "cancelClose") {
      // The person kept the window, and Ohm open.
      frame->CancelClose();
      host.CancelQuit();
    } else if (frame && action == "exitPageFullscreen") {
      frame->ExitPageFullscreen();
    } else if (frame && action == "fullscreen") {
      // The window's buttons hear the change in ohmWindowState too.
      views::Widget* widget = frame->widget();
      if (!frame->ExitPageFullscreen()) widget->SetFullscreen(!widget->IsFullscreen());
      return Text(base::WriteJson(base::DictValue().Set("fullscreen", widget->IsFullscreen())).value_or("{}"));
    } else if (frame && action == "bringAllToFront") {
      host.BringAllForward(frame);
    } else {
      return {OHM_INVALID_ARGUMENT, {}};
    }
    return {OHM_OK, {}};
  }
  return {OHM_INVALID_ARGUMENT, {}};
}

std::optional<std::string> DesktopBridge::SpaceFor(const std::string& profile) const {
  const auto found = spaces_by_profile_.find(base::ToUpperASCII(profile));
  if (found == spaces_by_profile_.end()) return std::nullopt;
  return found->second;
}

std::string DesktopBridge::Window() {
  if (!web_ui()) return {};
  if (DesktopFrame* frame = DesktopHost::Get().FrameForContents(web_ui()->GetWebContents())) return frame->window();
  std::string window;
  net::GetValueForKeyInQuery(web_ui()->GetWebContents()->GetVisibleURL(), "window", &window);
  return window;
}

void DesktopBridge::CloseRequested(bool last, base::ListValue stack, base::ListValue pages, std::string_view reason) {
  CallJavascriptFunction("ohmCloseRequested", base::Value(last), base::Value(std::move(stack)),
                         base::Value(std::move(pages)), base::Value(reason));
}

void DesktopBridge::OfferExternalApplication(const std::string& request, const std::string& page,
                                             const GURL& url, const url::Origin& origin) {
  if (!IsJavascriptAllowed()) return;
  auto site = base::DictValue().Set("scheme", origin.scheme()).Set("host", origin.host())
                              .Set("port", origin.port());
  CallJavascriptFunction("ohmExternalApplication", base::Value(request), base::Value(page),
                         base::Value(url.spec()), base::Value(std::move(site)));
}

void DesktopBridge::OpenExternal(base::ListValue urls, base::ListValue stack) {
  if (!IsJavascriptAllowed()) return;
  CallJavascriptFunction("ohmOpenExternal", base::Value(std::move(urls)), base::Value(std::move(stack)));
}

void DesktopBridge::OpenAddresses(base::ListValue urls) {
  if (!IsJavascriptAllowed()) return;
  CallJavascriptFunction("ohmOpenAddresses", base::Value(std::move(urls)));
}

void DesktopBridge::PageMenu(int token, const std::string& page, base::DictValue params, base::ListValue items) {
  if (!IsJavascriptAllowed()) return;
  CallJavascriptFunction("ohmPageMenu", base::Value(token), base::Value(page), base::Value(std::move(params)),
                         base::Value(std::move(items)));
}

void DesktopBridge::WindowState(const base::DictValue& state) {
  if (!IsJavascriptAllowed()) return;
  CallJavascriptFunction("ohmWindowState", base::Value(state.Clone()));
}

void DesktopBridge::HistorySwipe(const std::string& page, float progress,
                                 bool complete) {
  if (!IsJavascriptAllowed()) return;
  CallJavascriptFunction("ohmHistorySwipe", base::Value(page),
                         base::Value(static_cast<double>(progress)), base::Value(complete));
}

void DesktopBridge::RunCommand(const std::string& command) {
  if (!IsJavascriptAllowed()) return;
  CallJavascriptFunction("ohmShortcut", base::Value(command));
}

void DesktopBridge::RunPageZoomStep(const std::string& page, bool zoom_in) {
  if (!IsJavascriptAllowed()) return;
  CallJavascriptFunction("ohmPageZoomStep", base::Value(page), base::Value(zoom_in));
}

void DesktopBridge::ReplaceEngineAutofillPage(const std::string& page, bool empty) {
  if (!IsJavascriptAllowed()) return;
  CallJavascriptFunction("ohmReplaceEngineAutofillPage", base::Value(page), base::Value(empty));
}

void DesktopBridge::PageKept(const std::string& command) {
  if (!IsJavascriptAllowed()) return;
  CallJavascriptFunction("ohmPageKept", base::Value(command));
}

void DesktopBridge::Changes(const CoreReply& batch) {
  if (!IsJavascriptAllowed()) return;
  CallJavascriptFunction("ohmKernelChanges", base::Value(batch.status), base::Value(base::Base64Encode(batch.bytes)));
}

void DesktopBridge::Presentation(const std::vector<uint8_t>& presentation,
                                 std::optional<gfx::RectF> link_bounds) {
  if (!IsJavascriptAllowed()) return;
  base::Value bounds;
  if (link_bounds) {
    bounds = base::Value(base::DictValue().Set("x", link_bounds->x()).Set("y", link_bounds->y())
        .Set("width", link_bounds->width()).Set("height", link_bounds->height()));
  }
  CallJavascriptFunction("ohmEnginePresentation", base::Value(base::Base64Encode(presentation)), bounds);
}

void DesktopBridge::LinkPull(base::DictValue report) {
  if (!IsJavascriptAllowed()) return;
  CallJavascriptFunction("ohmLinkPull", base::Value(std::move(report)));
}

void DesktopBridge::SidePanelsChanged() {
  if (IsJavascriptAllowed()) CallJavascriptFunction("ohmSidePanelsChanged");
}

void DesktopBridge::PageZoomChanged(const std::string& page, double factor) {
  if (!IsJavascriptAllowed()) return;
  CallJavascriptFunction("ohmPageZoomChanged", base::Value(page), base::Value(factor));
}

void DesktopBridge::Unavailable(int feature) {
  if (!IsJavascriptAllowed()) return;
  CallJavascriptFunction("ohmUnavailable", base::Value(feature));
}

void DesktopBridge::Notice(const std::string& message, const std::string& kind) {
  if (!IsJavascriptAllowed()) return;
  CallJavascriptFunction("ohmEngineNotice", base::Value(message), base::Value(kind));
}

}  // namespace ohm
