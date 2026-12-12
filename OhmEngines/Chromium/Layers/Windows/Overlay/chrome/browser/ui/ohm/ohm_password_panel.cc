#include "chrome/browser/ui/ohm/ohm_password_panel.h"

#include <windows.h>
#include <userconsentverifierinterop.h>
#include <windows.security.credentials.ui.h>
#include <wrl/client.h>

#include <algorithm>
#include <array>
#include <cstring>
#include <memory>
#include <optional>
#include <string_view>
#include <utility>

#include "base/command_line.h"
#include "base/containers/span.h"
#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/logging.h"
#include "base/no_destructor.h"
#include "base/rand_util.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "base/task/single_thread_task_runner.h"
#include "base/threading/platform_thread.h"
#include "base/timer/timer.h"
#include "base/values.h"
#include "base/uuid.h"
#include "base/win/core_winrt_util.h"
#include "base/win/hstring_reference.h"
#include "base/win/post_async_results.h"
#include "crypto/hmac.h"
#include "chrome/browser/ui/ohm/ohm_engine_binding.h"
#include "ui/base/ime/text_input_type.h"
#include "ui/base/models/simple_combobox_model.h"
#include "ui/views/accessibility/view_accessibility.h"
#include "ui/views/controls/button/checkbox.h"
#include "ui/views/controls/button/md_text_button.h"
#include "ui/views/controls/combobox/combobox.h"
#include "ui/views/controls/label.h"
#include "ui/views/controls/scroll_view.h"
#include "ui/views/controls/textarea/textarea.h"
#include "ui/views/controls/textfield/textfield.h"
#include "ui/views/controls/textfield/textfield_controller.h"
#include "ui/views/layout/box_layout.h"
#include "ui/views/widget/widget.h"
#include "ui/views/win/hwnd_util.h"
#include "ui/views/widget/desktop_aura/desktop_native_widget_aura.h"
#include "ui/views/widget/widget_observer.h"
#include "ui/views/window/dialog_delegate.h"
#include "ui/views/window/non_client_view.h"

namespace ohm {
namespace {

constexpr auto kRevealLifetime = base::Seconds(30);
constexpr auto kClipboardLifetime = base::Seconds(60);
constexpr auto kClipboardShutdownWait = base::Seconds(1);

std::string_view Bytes(const uint8_t* bytes, size_t count) {
  return count ? std::string_view(reinterpret_cast<const char*>(bytes), count)
               : std::string_view();
}

// Check ownership under the same clipboard lock used to clear the data.
class ProtectedClipboard {
 public:
  static ProtectedClipboard& Get() {
    static base::NoDestructor<ProtectedClipboard> clipboard;
    return *clipboard;
  }

  static bool HasCopy() {
    const auto format = MarkerFormat();
    return format && ::IsClipboardFormatAvailable(format);
  }

  bool Write(HWND owner, std::u16string_view password,
             base::TimeDelta lifetime = kClipboardLifetime) {
    if (!owner || password.empty() || password.find(u'\0') != std::u16string_view::npos ||
        !::OpenClipboard(owner)) {
      return false;
    }
    const UINT exclusion =
        ::RegisterClipboardFormatW(L"ExcludeClipboardContentFromMonitorProcessing");
    constexpr DWORD exclude = 1;
    const UINT marker = MarkerFormat();
    const bool opened = exclusion && marker && ::EmptyClipboard();
    Copy copy(password);
    const bool written = opened && Put(exclusion, &exclude, sizeof(exclude)) &&
                         Put(marker, copy.ticket.data(), copy.ticket.size()) &&
                         Put(CF_UNICODETEXT, password.data(),
                             password.size() * sizeof(char16_t), sizeof(char16_t));
    if (written) {
      copy_ = copy;
      timer_.Start(FROM_HERE, lifetime, this, &ProtectedClipboard::Clear);
    } else if (opened) {
      ::EmptyClipboard();
      copy_.reset();
    }
    ::CloseClipboard();
    return written;
  }

  void ClearForShutdown() {
    timer_.Stop();
    // Both quit and end-session can exit before the UI loop runs again.
    const auto deadline = base::TimeTicks::Now() + kClipboardShutdownWait;
    while (!TryClear()) {
      if (base::TimeTicks::Now() >= deadline) {
        LOG(ERROR) << "Could not clear the protected password from the clipboard before shutdown";
        return;
      }
      base::PlatformThread::Sleep(base::Milliseconds(20));
    }
  }

 private:
  void Clear() {
    if (!TryClear()) {
      timer_.Start(FROM_HERE, base::Milliseconds(200), this, &ProtectedClipboard::Clear);
    }
  }

  bool TryClear() {
    if (!copy_) return true;
    if (!::OpenClipboard(nullptr)) return false;
    const bool cleared = !copy_->StillOnClipboard() || ::EmptyClipboard();
    ::CloseClipboard();
    if (cleared) copy_.reset();
    return cleared;
  }

  static UINT MarkerFormat() {
    static const UINT format = ::RegisterClipboardFormatW(L"OhmProtectedPassword-v1");
    return format;
  }

  // Windows may advance its sequence as it synthesizes other text formats.
  // The ticket survives those changes. A keyed comparison also checks that the
  // text stayed the same, even if a clipboard manager cloned our other formats.
  struct Copy {
    std::array<uint8_t, 16> ticket;
    std::array<uint8_t, 32> hash_key;
    std::array<uint8_t, crypto::hash::kSha256Size> digest;
    size_t length;

    explicit Copy(std::u16string_view password) : length(password.size()) {
      base::RandBytes(ticket);
      base::RandBytes(hash_key);
      digest = Digest(password);
    }

    std::array<uint8_t, crypto::hash::kSha256Size> Digest(std::u16string_view text) const {
      return crypto::hmac::SignSha256(hash_key, base::as_byte_span(text));
    }

    bool StillOnClipboard() const {
      HGLOBAL marker = ::GetClipboardData(MarkerFormat());
      if (!marker || ::GlobalSize(marker) < ticket.size()) return false;
      const void* bytes = ::GlobalLock(marker);
      if (!bytes) return false;
      const bool same_ticket = !memcmp(bytes, ticket.data(), ticket.size());
      ::GlobalUnlock(marker);
      if (!same_ticket) return false;

      HGLOBAL text = ::GetClipboardData(CF_UNICODETEXT);
      if (!text || ::GlobalSize(text) < (length + 1) * sizeof(char16_t)) return false;
      const auto* value = static_cast<const char16_t*>(::GlobalLock(text));
      if (!value) return false;
      const bool unchanged = value[length] == u'\0' && Digest({value, length}) == digest;
      ::GlobalUnlock(text);
      return unchanged;
    }
  };

  static bool Put(UINT format, const void* data, size_t length, size_t suffix = 0) {
    HGLOBAL storage = ::GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, length + suffix);
    if (!storage) {
      return false;
    }
    if (void* target = ::GlobalLock(storage)) {
      memcpy(target, data, length);
      ::GlobalUnlock(storage);
      if (::SetClipboardData(format, storage)) {
        return true;
      }
      if (void* failed = ::GlobalLock(storage)) {
        ::SecureZeroMemory(failed, length + suffix);
        ::GlobalUnlock(storage);
      }
    }
    ::GlobalFree(storage);
    return false;
  }

  std::optional<Copy> copy_;
  base::OneShotTimer timer_;
};

using ABI::Windows::Security::Credentials::UI::UserConsentVerificationResult;
using VerificationOperation = ABI::Windows::Foundation::IAsyncOperation<UserConsentVerificationResult>;
using Verified = base::OnceCallback<void(bool)>;

Microsoft::WRL::ComPtr<VerificationOperation> Verify(
    HWND owner, const std::u16string& prompt, Verified done) {
  // Only the host's isolated development vault can open this panel.
  const auto mode = base::CommandLine::ForCurrentProcess()->GetSwitchValueASCII(
      "ohm-develop-login-verification");
  if (mode == "allow" || mode == "deny") {
    base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(std::move(done), mode == "allow"));
    return nullptr;
  }

  Microsoft::WRL::ComPtr<IUserConsentVerifierInterop> verifier;
  HRESULT result = base::win::GetActivationFactory<
      IUserConsentVerifierInterop,
      RuntimeClass_Windows_Security_Credentials_UI_UserConsentVerifier>(&verifier);
  Microsoft::WRL::ComPtr<VerificationOperation> verification;
  if (SUCCEEDED(result)) {
    result = verifier->RequestVerificationForWindowAsync(
        owner, base::win::HStringReference(base::UTF16ToWide(prompt).c_str()).Get(),
        __uuidof(VerificationOperation), &verification);
  }
  if (FAILED(result)) {
    base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(std::move(done), false));
    return nullptr;
  }
  auto [completion, fallback] = base::SplitOnceCallback(std::move(done));
  auto [success, failure] = base::SplitOnceCallback(std::move(completion));
  result = base::win::PostAsyncHandlers(
      verification.Get(),
      base::BindOnce(
          [](Verified callback, UserConsentVerificationResult answer) {
            std::move(callback).Run(answer == ABI::Windows::Security::Credentials::UI::
                UserConsentVerificationResult_Verified);
          }, std::move(success)),
      base::BindOnce([](Verified callback, HRESULT) { std::move(callback).Run(false); },
                     std::move(failure)));
  if (FAILED(result)) {
    base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(std::move(fallback), false));
    return nullptr;
  }
  return verification;
}

struct PanelLabels {
  const char16_t* title;
  const char16_t* button;
  bool editor;
  bool verify;
};

PanelLabels Labels(PasswordAction action) {
  switch (action) {
    case PasswordAction::kAdd: return {u"Add Password", u"Continue", true, true};
    case PasswordAction::kEdit: return {u"Edit Password", u"Continue", true, true};
    case PasswordAction::kReveal: return {u"Reveal Password", u"Reveal", false, true};
    case PasswordAction::kCompareImport: return {u"View Passwords", u"Reveal", false, true};
    case PasswordAction::kShowCode: return {u"Code", u"Show Code", false, true};
    case PasswordAction::kNotes: return {u"Notes", u"Show Notes", false, true};
    case PasswordAction::kCopy: return {u"Copy Password", u"Copy", false, true};
    case PasswordAction::kRemove: return {u"Delete Selected Passwords?", u"Delete", false, false};
    case PasswordAction::kRemoveUnreadable:
      return {u"Remove Passwords Ohm Can’t Read?", u"Remove", false, false};
    case PasswordAction::kMove: return {u"Move Selected Passwords?", u"Move", false, false};
  }
}

struct ImportPasswordComparison {
  engine::Guid review;
  int account_row;
};

// Plaintext enters the dialog only after verification and display affinity.
class HttpAuthenticationPanel final : public views::DialogDelegate,
                                      public views::WidgetObserver {
 public:
  HttpAuthenticationPanel(const std::u16string& origin,
                          const std::u16string& realm,
                          bool secure,
                          bool retry,
                          const std::u16string& saving_space,
                          HttpAuthenticationAnswer answer)
      : answer_(std::move(answer)) {
    SetTitle(u"Sign In to " + origin);
    SetModalType(ui::mojom::ModalType::kWindow);
    set_use_custom_frame(false);
    SetButtonLabel(ui::mojom::DialogButton::kOk, u"Sign In");
    auto contents = std::make_unique<views::View>();
    contents->SetLayoutManager(std::make_unique<views::BoxLayout>(
        views::BoxLayout::Orientation::kVertical, gfx::Insets(16), 8));
    if (!realm.empty()) {
      Describe(*contents, u"Realm: " + realm);
    }
    if (retry) Describe(*contents, u"The previous credentials were not accepted.");
    if (!secure) Describe(*contents, u"The connection is not protected by HTTPS.");
    username_ = Field(*contents, u"Username");
    password_ = Field(*contents, u"Password");
    password_->SetTextInputType(ui::TEXT_INPUT_TYPE_PASSWORD);
    if (!saving_space.empty()) {
      save_ = contents->AddChildView(std::make_unique<views::Checkbox>(u"Save in " + saving_space));
      save_->SetChecked(true);
    }
    SetContentsView(std::move(contents));
  }

  ~HttpAuthenticationPanel() override {
    if (answer_) std::move(answer_).Run(false, {}, {}, false);
  }

  base::ScopedClosureRunner Show(views::Widget* parent) {
    widget_ = std::make_unique<views::Widget>();
    auto params = GetDialogWidgetInitParams(this, nullptr, parent->GetNativeView(), {});
    params.ownership = views::Widget::InitParams::CLIENT_OWNS_WIDGET;
    params.native_widget = new views::DesktopNativeWidgetAura(widget_.get());
    widget_->Init(std::move(params));
    widget_->AddObserver(this);
    const HWND window = views::HWNDForWidget(widget_.get());
    if (window && ::SetWindowDisplayAffinity(window, WDA_EXCLUDEFROMCAPTURE)) {
      widget_->Show();
    } else {
      widget_->Close();
    }
    return base::ScopedClosureRunner(
        base::BindOnce(&HttpAuthenticationPanel::Dismiss, weak_.GetWeakPtr()));
  }

  void WidgetIsZombie(views::Widget* widget) override {
    widget->RemoveObserver(this);
    base::SingleThreadTaskRunner::GetCurrentDefault()->DeleteSoon(FROM_HERE, this);
  }

  views::View* GetInitiallyFocusedView() override { return username_; }

  bool Accept() override {
    if (answer_ && widget_->IsActive()) {
      std::u16string username(username_->GetText());
      std::u16string password(password_->GetText());
      ClearFields();
      std::move(answer_).Run(true, std::move(username), std::move(password),
                             save_ && save_->GetChecked());
    }
    return true;
  }

  void OnWidgetActivationChanged(views::Widget* widget, bool active) override {
    if (!active) {
      ClearFields();
      widget->Close();
    }
  }

 private:
  static void Describe(views::View& contents, const std::u16string& message) {
    auto* label = contents.AddChildView(std::make_unique<views::Label>(message));
    label->SetHorizontalAlignment(gfx::ALIGN_LEFT);
    label->SetMaximumWidth(320);
  }

  static views::Textfield* Field(views::View& contents, std::u16string label) {
    auto* field = contents.AddChildView(std::make_unique<views::Textfield>());
    field->SetPlaceholderText(label);
    field->GetViewAccessibility().SetName(label);
    return field;
  }

  void ClearFields() {
    username_->SetText(u"");
    password_->SetText(u"");
  }

  void Dismiss() {
    answer_.Reset();
    if (!widget_->IsClosed()) {
      ClearFields();
      widget_->Close();
    }
  }

  HttpAuthenticationAnswer answer_;
  raw_ptr<views::Textfield> username_ = nullptr;
  raw_ptr<views::Textfield> password_ = nullptr;
  raw_ptr<views::Checkbox> save_ = nullptr;
  std::unique_ptr<views::Widget> widget_;
  base::WeakPtrFactory<HttpAuthenticationPanel> weak_{this};
};

class PasswordPanel final : public views::DialogDelegate,
                            public views::WidgetObserver,
                            public views::TextfieldController {
 public:
  PasswordPanel(CoreLibrary* core,
                LoginSessionLookup session,
                PasswordAction action,
                std::string selection,
                LoginActionDone done,
                std::optional<ImportPasswordComparison> comparison = std::nullopt)
      : core_(core), session_(std::move(session)), action_(action),
        selection_(std::move(selection)), done_(std::move(done)), comparison_(comparison) {
    const auto labels = Labels(action_);
    SetTitle(labels.title);
    SetModalType(ui::mojom::ModalType::kWindow);
    set_use_custom_frame(false);
    SetButtonLabel(ui::mojom::DialogButton::kOk, labels.button);
    auto contents = std::make_unique<views::View>();
    contents->SetLayoutManager(std::make_unique<views::BoxLayout>(
        views::BoxLayout::Orientation::kVertical, gfx::Insets(16), 8));
    status_ = contents->AddChildView(std::make_unique<views::Label>());
    status_->SetMultiLine(true);
    status_->SetHorizontalAlignment(gfx::ALIGN_LEFT);
    if (labels.editor) {
      editor_ = contents->AddChildView(std::make_unique<views::View>());
      editor_->SetLayoutManager(std::make_unique<views::BoxLayout>(
          views::BoxLayout::Orientation::kVertical, gfx::Insets(), 8));
      site_ = Field(u"Website");
      username_ = Field(u"Username");
      password_ = Field(u"Password");
      password_->SetTextInputType(ui::TEXT_INPUT_TYPE_PASSWORD);
      editor_->AddChildView(std::make_unique<views::MdTextButton>(
          base::BindRepeating(&PasswordPanel::Generate, base::Unretained(this)),
          u"Use Strong Password"));
      additional_sites_ = Multiline(editor_, u"Additional Websites (one per line)");
      notes_ = Multiline(editor_, u"Notes");
      editor_->SetVisible(false);
    }
    if (core_->HasLoginCodes()) {
      if (action_ == PasswordAction::kShowCode) BuildCodeViewer(contents.get());
    }
    if (action_ == PasswordAction::kNotes) {
      notes_ = Multiline(contents.get(), u"Notes");
      notes_->SetReadOnly(true);
      notes_->SetVisible(false);
    }
    if (action_ == PasswordAction::kRemove || action_ == PasswordAction::kRemoveUnreadable) {
      status_->SetText(u"This cannot be undone.");
    }
    SetContentsView(std::move(contents));
  }

  ~PasswordPanel() override {
    weak_.InvalidateWeakPtrs();
    Finish(comparison_result_.value_or(revealed_ ? OHM_OK : OHM_EMPTY));
  }

  base::ScopedClosureRunner CancelOnRelease() {
    return base::ScopedClosureRunner(
        base::BindOnce(&PasswordPanel::CloseComparison, weak_.GetWeakPtr()));
  }

  void Show(views::Widget* parent) {
    widget_ = std::make_unique<views::Widget>();
    auto params = GetDialogWidgetInitParams(this, nullptr, parent->GetNativeView(), {});
    params.ownership = views::Widget::InitParams::CLIENT_OWNS_WIDGET;
    params.native_widget = new views::DesktopNativeWidgetAura(widget_.get());
    widget_->Init(std::move(params));
    widget_->AddObserver(this);
    widget_->Show();
  }

  void WidgetIsZombie(views::Widget* widget) override {
    widget->RemoveObserver(this);
    base::SingleThreadTaskRunner::GetCurrentDefault()->DeleteSoon(FROM_HERE, this);
  }

  bool Accept() override {
    const uint64_t login = session_.Run();
    if (!login) {
      return true;
    }
    if (!Labels(action_).verify) {
      Finish(action_ == PasswordAction::kMove ? core_->MoveLogins(login, selection_)
                                            : core_->RemoveLogins(login, selection_));
      return true;
    }
    if (authorized_ && password_) {
      if (setting_up_code_) {
        ReadCodeInput();
        return false;
      }
      return Save(login);
    }
    if (pending_ || authorized_) {
      return false;
    }
    const HWND window = views::HWNDForWidget(GetWidget());
    if (!window) return true;
    pending_ = true;
    timeout_.Start(FROM_HERE, base::Minutes(2), GetWidget(), &views::Widget::Close);
    verification_ = Verify(window, GetWindowTitle(),
                           base::BindOnce(&PasswordPanel::AfterVerification, weak_.GetWeakPtr()));
    return false;
  }

  void OnWidgetActivationChanged(views::Widget* widget, bool active) override {
    if (authorized_ && !active) {
      ClearFields();
      widget->Close();
    }
  }

  void WindowClosing() override {
    weak_.InvalidateWeakPtrs();
    if (verification_) {
      Microsoft::WRL::ComPtr<ABI::Windows::Foundation::IAsyncInfo> operation;
      if (SUCCEEDED(verification_.As(&operation))) operation->Cancel();
      verification_.Reset();
    }
    timeout_.Stop();
    ClearFields();
    views::DialogDelegate::WindowClosing();
  }

 private:
  views::Textfield* Field(const std::u16string& name) {
    auto* label = editor_->AddChildView(std::make_unique<views::Label>(name));
    label->SetHorizontalAlignment(gfx::ALIGN_LEFT);
    auto* field = editor_->AddChildView(std::make_unique<views::Textfield>());
    field->GetViewAccessibility().SetName(name);
    return field;
  }

  views::Textarea* Multiline(views::View* parent, const std::u16string& name) {
    auto* label = parent->AddChildView(std::make_unique<views::Label>(name));
    label->SetHorizontalAlignment(gfx::ALIGN_LEFT);
    auto* field = parent->AddChildView(std::make_unique<views::Textarea>());
    field->GetViewAccessibility().SetName(name);
    field->SetPreferredSize(gfx::Size(320, 72));
    return field;
  }

  void Generate() {
    const uint64_t login = session_.Run();
    if (!login || !authorized_ || !password_) {
      return;
    }
    const auto result = core_->GeneratePassword(
        login, password_.get(),
        [](void* target, const uint8_t* password, size_t size) -> ohm_status_t {
          auto text = base::UTF8ToUTF16(Bytes(password, size));
          auto* field = static_cast<views::Textfield*>(target);
          field->SetText(text);
          ::SecureZeroMemory(text.data(), text.size() * sizeof(char16_t));
          field->RequestFocus();
          return OHM_OK;
        });
    if (result != OHM_OK) {
      status_->SetText(u"Ohm couldn’t generate a password.");
    }
  }

  bool Save(uint64_t login) {
    std::string secret = base::UTF16ToUTF8(password_->GetText());
    std::string annotation = base::UTF16ToUTF8(notes_->GetText());
    const auto status = core_->SaveLogin(login, selection_, base::UTF16ToUTF8(site_->GetText()),
                                        base::UTF16ToUTF8(username_->GetText()), secret, annotation,
                                        base::UTF16ToUTF8(additional_sites_->GetText()), code_change_);
    ::SecureZeroMemory(secret.data(), secret.size());
    ::SecureZeroMemory(annotation.data(), annotation.size());
    if (status != OHM_OK) {
      status_->SetText(u"Check the websites, password and notes. This account may already be saved.");
      return false;
    }
    ClearFields();
    Finish(OHM_OK);
    return true;
  }

  void AfterVerification(bool verified) {
    verification_.Reset();
    pending_ = false;
    timeout_.Stop();
    const uint64_t login = session_.Run();
    if (!verified || !login) {
      GetWidget()->Close();
      return;
    }
    const HWND window = views::HWNDForWidget(GetWidget());
    if (!window || (action_ != PasswordAction::kCopy &&
                    !::SetWindowDisplayAffinity(window, WDA_EXCLUDEFROMCAPTURE))) {
      Finish(OHM_INTERNAL_ERROR);
      GetWidget()->Close();
      return;
    }
    authorized_ = true;
    if (action_ == PasswordAction::kAdd) {
      OpenEditor();
      return;
    }
    if (action_ == PasswordAction::kShowCode) {
      ShowCode(login);
      return;
    }
    if (comparison_) {
      CompareImport(login);
      return;
    }
    const auto result = core_->ReadLogin(
        login, selection_, this,
        [](void* target, const uint8_t* website, size_t website_size,
           const uint8_t* username, size_t username_size,
           const uint8_t* password, size_t password_size,
           const uint8_t* notes, size_t notes_size,
           const uint8_t* additional_sites, size_t sites_size, int32_t supports_codes) -> ohm_status_t {
          auto* panel = static_cast<PasswordPanel*>(target);
          panel->supports_codes_ = supports_codes != 0;
          return panel->Receive(
              Bytes(website, website_size), Bytes(username, username_size), Bytes(password, password_size),
              Bytes(notes, notes_size), Bytes(additional_sites, sites_size));
        });
    if (action_ == PasswordAction::kCopy || result != OHM_OK) {
      Finish(copy_result_.value_or(result));
      GetWidget()->Close();
      return;
    }
    if (action_ == PasswordAction::kEdit) {
      if (supports_codes_ && core_->HasLoginCodes()) {
        // ReadLogin has released the vault transaction before we read again.
        BuildCodeEditor();
        has_stored_code_ = ReadCode(login, std::nullopt) == OHM_OK;
        UpdateCodeEditor();
        code_timer_.Start(FROM_HERE, base::Seconds(1), this, &PasswordPanel::RefreshCode);
      }
      OpenEditor();
    }
  }

  void CompareImport(uint64_t login) {
    if (!GetWidget()->IsActive()) {
      CloseComparison();
      return;
    }
    auto list = std::make_unique<views::View>();
    list->SetLayoutManager(std::make_unique<views::BoxLayout>(
        views::BoxLayout::Orientation::kVertical, gfx::Insets(), 8));
    comparison_values_ = list.get();
    const auto result = core_->CompareLoginImport(
        login, comparison_->review, comparison_->account_row, this,
        [](void* target, int32_t index, int32_t count, const uint8_t* password, size_t size) {
          return static_cast<PasswordPanel*>(target)->AddComparisonValue(
              index, count, Bytes(password, size));
        });
    if (result != OHM_OK) {
      comparison_result_ = result;
      CloseComparison();
      return;
    }
    auto* scroll = GetContentsView()->AddChildView(std::make_unique<views::ScrollView>());
    scroll->ClipHeightTo(0, 360);
    scroll->SetContents(std::move(list));
    revealed_ = true;
    SetButtons(static_cast<int>(ui::mojom::DialogButton::kCancel));
    SetButtonLabel(ui::mojom::DialogButton::kCancel, u"Hide Passwords");
    Resize();
    timeout_.Start(FROM_HERE, kRevealLifetime, this, &PasswordPanel::CloseComparison);
  }

  ohm_status_t AddComparisonValue(int index, int count, std::string_view password) {
    std::u16string title = index == 0 ? u"Current" : u"Imported";
    if (index != 0 && count > 1) {
      title += u" " + base::NumberToString16(index);
    }
    auto* label = comparison_values_->AddChildView(std::make_unique<views::Label>(title));
    label->SetHorizontalAlignment(gfx::ALIGN_LEFT);
    auto* value = comparison_values_->AddChildView(std::make_unique<views::Label>());
    value->SetHorizontalAlignment(gfx::ALIGN_LEFT);
    value->SetMultiLine(true);
    value->SetAllowCharacterBreak(true);
    value->SetMaximumWidth(420);
    value->SetHandlesTooltips(false);
    value->GetViewAccessibility().SetName(u"Password value shown visually");
    value->GetViewAccessibility().SetIsIgnored(true);
    auto secret = base::UTF8ToUTF16(password);
    value->SetText(secret);
    ::SecureZeroMemory(secret.data(), secret.size() * sizeof(char16_t));
    return OHM_OK;
  }

  void CloseComparison() {
    weak_.InvalidateWeakPtrs();
    ClearFields();
    GetWidget()->Close();
  }

  ohm_status_t Receive(std::string_view website, std::string_view username, std::string_view password,
                          std::string_view notes, std::string_view additional_sites) {
    if (action_ == PasswordAction::kNotes) {
      SetNotes(notes);
      notes_->SetVisible(true);
      revealed_ = true;
      SetButtons(static_cast<int>(ui::mojom::DialogButton::kCancel));
      Resize();
      timeout_.Start(FROM_HERE, kRevealLifetime, this, &PasswordPanel::ExpireReveal);
      return OHM_OK;
    }
    std::u16string secret = base::UTF8ToUTF16(password);
    if (action_ == PasswordAction::kEdit) {
      site_->SetText(base::UTF8ToUTF16(website));
      username_->SetText(base::UTF8ToUTF16(username));
      password_->SetText(secret);
      additional_sites_->SetText(base::UTF8ToUTF16(additional_sites));
      SetNotes(notes);
    } else if (action_ == PasswordAction::kReveal) {
      status_->SetText(secret);
      revealed_ = true;
      SetButtons(static_cast<int>(ui::mojom::DialogButton::kCancel));
      Resize();
      timeout_.Start(FROM_HERE, kRevealLifetime, this, &PasswordPanel::ExpireReveal);
    } else {
      // The vault reports a rejected sink as cancellation. Keep the result
      // of delivering the password to the clipboard separate.
      copy_result_ = ProtectedClipboard::Get().Write(views::HWNDForWidget(GetWidget()), secret)
                         ? OHM_OK : OHM_INTERNAL_ERROR;
    }
    ::SecureZeroMemory(secret.data(), secret.size() * sizeof(char16_t));
    return copy_result_.value_or(OHM_OK);
  }

  void BuildCodeViewer(views::View* parent) {
    code_display_ = parent->AddChildView(std::make_unique<views::Label>());
    code_display_->SetHorizontalAlignment(gfx::ALIGN_LEFT);
    code_display_->SetMultiLine(true);
    code_display_->SetVisible(false);
    copy_code_ = parent->AddChildView(std::make_unique<views::MdTextButton>(
        base::BindRepeating(&PasswordPanel::CopyCode, base::Unretained(this)), u"Copy Code"));
    copy_code_->SetVisible(false);
  }

  void BuildCodeEditor() {
    editor_->AddChildView(std::make_unique<views::Label>(u"Code"))->SetHorizontalAlignment(gfx::ALIGN_LEFT);
    code_display_ = editor_->AddChildView(std::make_unique<views::Label>());
    code_display_->SetHorizontalAlignment(gfx::ALIGN_LEFT);
    code_display_->SetMultiLine(true);
    set_up_code_ = editor_->AddChildView(std::make_unique<views::MdTextButton>(
        base::BindRepeating(&PasswordPanel::StartCodeSetup, base::Unretained(this)), u"Set Up Code…"));
    remove_code_ = editor_->AddChildView(std::make_unique<views::MdTextButton>(
        base::BindRepeating(&PasswordPanel::RemoveCode, base::Unretained(this)), u"Remove Code"));
    auto* input_label = editor_->AddChildView(std::make_unique<views::Label>(u"Paste setup key or link"));
    input_label->SetHorizontalAlignment(gfx::ALIGN_LEFT);
    code_input_label_ = input_label;
    code_input_ = editor_->AddChildView(std::make_unique<views::Textfield>());
    code_input_->GetViewAccessibility().SetName(u"Setup key or link");
    code_input_->SetTextInputType(ui::TEXT_INPUT_TYPE_PASSWORD);
    code_input_->set_controller(this);
    auto* setup = editor_->AddChildView(std::make_unique<views::View>());
    setup->SetLayoutManager(std::make_unique<views::BoxLayout>(
        views::BoxLayout::Orientation::kHorizontal, gfx::Insets(), 8));
    setup_buttons_ = setup;
    setup->AddChildView(std::make_unique<views::MdTextButton>(
        base::BindRepeating(&PasswordPanel::ReadCodeInput, base::Unretained(this)), u"Read Key"));
    add_code_ = setup->AddChildView(std::make_unique<views::MdTextButton>(
        base::BindRepeating(&PasswordPanel::AddCode, base::Unretained(this)), u"Add Code"));
    setup->AddChildView(std::make_unique<views::MdTextButton>(
        base::BindRepeating(&PasswordPanel::CancelCodeSetup, base::Unretained(this)), u"Cancel"));
  }

  void ShowCode(uint64_t login) {
    if (!code_display_ || !GetWidget()->IsActive() || ReadCode(login, std::nullopt) != OHM_OK) {
      GetWidget()->Close();
      return;
    }
    revealed_ = true;
    copy_code_->SetVisible(true);
    copy_code_->SetEnabled(can_add_code_);
    SetButtons(static_cast<int>(ui::mojom::DialogButton::kCancel));
    Resize();
    code_timer_.Start(FROM_HERE, base::Seconds(1), this, &PasswordPanel::RefreshCode);
    timeout_.Start(FROM_HERE, kRevealLifetime, this, &PasswordPanel::ExpireReveal);
  }

  void StartCodeSetup() {
    setting_up_code_ = true;
    UpdateCodeEditor();
    code_input_->RequestFocus();
  }

  void CancelCodeSetup() {
    setting_up_code_ = false;
    code_input_->SetText({});
    EraseCodeInput(code_preview_);
    RefreshCode();
    UpdateCodeEditor();
  }

  void ContentsChanged(views::Textfield* sender, const std::u16string& text) override {
    if (sender != code_input_) return;
    EraseCodeInput(code_preview_);
    RefreshCode();
    UpdateCodeEditor();
  }

  void ReadCodeInput() {
    if (code_input_->GetText().empty()) return;
    EraseCodeInput(code_preview_);
    auto preview = base::UTF16ToUTF8(code_input_->GetText());
    code_input_->SetText({});
    code_preview_.emplace(std::move(preview));
    RefreshCode();
    UpdateCodeEditor();
    if (can_add_code_) add_code_->RequestFocus();
  }

  void AddCode() {
    if (!code_preview_ || !can_add_code_ || !code_input_->GetText().empty()) return;
    EraseCodeInput(code_change_);
    code_change_.swap(code_preview_);
    CancelCodeSetup();
  }

  void RemoveCode() {
    EraseCodeInput(code_change_);
    code_change_.emplace();
    RefreshCode();
    UpdateCodeEditor();
    set_up_code_->RequestFocus();
  }

  void UpdateCodeEditor() {
    const bool has_code = code_change_ ? !code_change_->empty() : has_stored_code_;
    set_up_code_->SetVisible(!setting_up_code_ && !has_code);
    remove_code_->SetVisible(!setting_up_code_ && has_code);
    code_input_->SetVisible(setting_up_code_);
    code_input_label_->SetVisible(setting_up_code_);
    setup_buttons_->SetVisible(setting_up_code_);
    add_code_->SetEnabled(can_add_code_);
    Resize();
  }

  void RefreshCode() {
    if (!authorized_ || !GetWidget()->IsActive()) return;
    uint64_t login = session_.Run();
    if (!login) {
      ClearFields();
      GetWidget()->Close();
      return;
    }
    const auto& input = setting_up_code_ ? code_preview_ : code_change_;
    if ((setting_up_code_ && !input) || (!setting_up_code_ && input && input->empty()) ||
        ReadCode(login, input) != OHM_OK) {
      can_add_code_ = false;
      code_display_->SetText({});
      code_display_->SetVisible(false);
      if (action_ == PasswordAction::kShowCode) GetWidget()->Close();
    }
  }

  void CopyCode() {
    if (!authorized_ || !GetWidget()->IsActive()) return;
    struct CopyTarget {
      HWND window;
    } target{views::HWNDForWidget(GetWidget())};
    const uint64_t login = session_.Run();
    if (!login) return;
    const auto result = core_->ReadLoginCode(
        login, selection_, std::nullopt, &target,
        [](void* data, const uint8_t*, size_t, const uint8_t* code,
           size_t size, int32_t seconds) -> ohm_status_t {
          auto text = base::UTF8ToUTF16(Bytes(code, size));
          const bool copied = ProtectedClipboard::Get().Write(
              static_cast<CopyTarget*>(data)->window, text, base::Seconds(seconds));
          ::SecureZeroMemory(text.data(), text.size() * sizeof(char16_t));
          return copied ? OHM_OK : OHM_EMPTY;
        });
    status_->SetText(result == OHM_OK ? u"Copied" : u"Ohm couldn’t copy the code.");
  }

  ohm_status_t ReadCode(uint64_t login, std::optional<std::string_view> preview) {
    if (!login) return OHM_EMPTY;
    return core_->ReadLoginCode(
        login, selection_, preview, this,
        [](void* data, const uint8_t* label, size_t label_size, const uint8_t* code,
           size_t size, int32_t seconds) -> ohm_status_t {
          auto& panel = *static_cast<PasswordPanel*>(data);
          auto text = base::UTF8ToUTF16(Bytes(label, label_size));
          panel.can_add_code_ = size > 0;
          if (size) {
            auto digits = base::UTF8ToUTF16(Bytes(code, size));
            if (digits.size() > 4) digits.insert(digits.size() / 2, 1, u' ');
            text.append(u"\n").append(digits).append(u"   ").append(base::NumberToString16(seconds)).append(u" s");
            ::SecureZeroMemory(digits.data(), digits.size() * sizeof(char16_t));
          }
          panel.code_display_->SetText(text);
          panel.code_display_->SetVisible(true);
          ::SecureZeroMemory(text.data(), text.size() * sizeof(char16_t));
          return OHM_OK;
        });
  }

  static void EraseCodeInput(std::optional<std::string>& text) {
    if (text) ::SecureZeroMemory(text->data(), text->size());
    text.reset();
  }

  void SetNotes(std::string_view notes) {
    auto text = base::UTF8ToUTF16(notes);
    notes_->SetText(text);
    ::SecureZeroMemory(text.data(), text.size() * sizeof(char16_t));
  }

  void OpenEditor() {
    SetButtonLabel(ui::mojom::DialogButton::kOk, u"Save");
    editor_->SetVisible(true);
    Resize();
    site_->RequestFocus();
  }

  void Resize() {
    GetWidget()->SetSize(GetWidget()->non_client_view()->GetPreferredSize());
  }

  void ExpireReveal() {
    ClearFields();
    Finish(OHM_OK);
    GetWidget()->Close();
  }

  void ClearFields() {
    status_->SetText({});
    if (password_) password_->SetText({});
    if (notes_) notes_->SetText({});
    code_timer_.Stop();
    if (code_display_) code_display_->SetText({});
    if (code_input_) code_input_->SetText({});
    EraseCodeInput(code_preview_);
    EraseCodeInput(code_change_);
    if (comparison_values_) {
      comparison_values_->RemoveAllChildViews();
      comparison_values_ = nullptr;
    }
  }

  void Finish(ohm_status_t status) {
    if (done_) std::move(done_).Run(status);
  }

  const raw_ptr<CoreLibrary> core_;
  LoginSessionLookup session_;
  const PasswordAction action_;
  const std::string selection_;
  LoginActionDone done_;
  const std::optional<ImportPasswordComparison> comparison_;
  raw_ptr<views::View> comparison_values_ = nullptr;
  raw_ptr<views::Label> status_ = nullptr;
  raw_ptr<views::View> editor_ = nullptr;
  raw_ptr<views::Textfield> site_ = nullptr;
  raw_ptr<views::Textfield> username_ = nullptr;
  raw_ptr<views::Textfield> password_ = nullptr;
  raw_ptr<views::Textarea> notes_ = nullptr;
  raw_ptr<views::Textarea> additional_sites_ = nullptr;
  raw_ptr<views::Label> code_display_ = nullptr;
  raw_ptr<views::MdTextButton> copy_code_ = nullptr;
  raw_ptr<views::MdTextButton> set_up_code_ = nullptr;
  raw_ptr<views::MdTextButton> remove_code_ = nullptr;
  raw_ptr<views::Textfield> code_input_ = nullptr;
  raw_ptr<views::View> code_input_label_ = nullptr;
  raw_ptr<views::View> setup_buttons_ = nullptr;
  raw_ptr<views::MdTextButton> add_code_ = nullptr;
  std::optional<std::string> code_preview_;
  std::optional<std::string> code_change_;
  base::RepeatingTimer code_timer_;
  bool setting_up_code_ = false;
  bool can_add_code_ = false;
  bool has_stored_code_ = false;
  bool supports_codes_ = false;
  bool pending_ = false;
  bool authorized_ = false;
  bool revealed_ = false;
  std::optional<ohm_status_t> copy_result_;
  std::optional<ohm_status_t> comparison_result_;
  Microsoft::WRL::ComPtr<VerificationOperation> verification_;
  base::OneShotTimer timeout_;
  std::unique_ptr<views::Widget> widget_;
  base::WeakPtrFactory<PasswordPanel> weak_{this};
};

void Stack(views::View* view, int inset = 0) {
  view->SetLayoutManager(std::make_unique<views::BoxLayout>(
      views::BoxLayout::Orientation::kVertical, gfx::Insets(inset), 8));
}

views::Textfield* Field(views::View* parent, std::u16string_view label) {
  auto title = std::make_unique<views::Label>(label);
  title->SetHorizontalAlignment(gfx::ALIGN_LEFT);
  parent->AddChildView(std::move(title));
  auto* field = parent->AddChildView(std::make_unique<views::Textfield>());
  field->GetViewAccessibility().SetName(std::u16string(label));
  return field;
}

views::MdTextButton* Button(views::View* parent, std::u16string_view title,
                                   base::RepeatingClosure action) {
  return parent->AddChildView(std::make_unique<views::MdTextButton>(std::move(action), std::u16string(title)));
}

// Native counterpart of BrowserAddressSettingsPane and BrowserAddressEditor.
// The list, search and editor share the parent Settings window's session.
class AddressPanel final : public views::DialogDelegate,
                           public views::WidgetObserver,
                           public views::TextfieldController {
 public:
  AddressPanel(CoreLibrary* core, LoginSessionLookup session)
      : core_(core), session_(std::move(session)), country_model_({}) {
    SetTitle(u"Addresses");
    SetModalType(ui::mojom::ModalType::kWindow);
    set_use_custom_frame(false);
    SetButtons(static_cast<int>(ui::mojom::DialogButton::kCancel));
    SetButtonLabel(ui::mojom::DialogButton::kCancel, u"Close");

    auto contents = std::make_unique<views::View>();
    Stack(contents.get(), 16);
    contents->SetPreferredSize(gfx::Size(480, 550));
    status_ = contents->AddChildView(std::make_unique<views::Label>());
    status_->SetMultiLine(true);
    status_->SetVisible(false);

    list_ = contents->AddChildView(std::make_unique<views::View>());
    Stack(list_);
    list_->AddChildView(std::make_unique<views::Label>(u"Shared with all Spaces."));
    search_ = Field(list_, u"Search addresses");
    search_->SetPlaceholderText(u"Search addresses");
    search_->SetController(this);
    rows_ = list_->AddChildView(std::make_unique<views::ScrollView>());
    rows_->ClipHeightTo(0, 358);
    Button(list_, u"Add Address", base::BindRepeating(&AddressPanel::Add, base::Unretained(this)));

    editor_ = contents->AddChildView(std::make_unique<views::View>());
    Stack(editor_);
    auto* scroll = editor_->AddChildView(std::make_unique<views::ScrollView>());
    scroll->ClipHeightTo(0, 440);
    auto form = std::make_unique<views::View>();
    Stack(form.get());
    AddField(form.get(), "label", u"Label");
    fields_.back().input->SetPlaceholderText(u"Home");
    form->AddChildView(std::make_unique<views::Label>(u"Name"));
    AddField(form.get(), "givenName", u"First name");
    AddField(form.get(), "additionalName", u"Middle name");
    AddField(form.get(), "familyName", u"Last name");
    AddField(form.get(), "organization", u"Organisation");
    form->AddChildView(std::make_unique<views::Label>(u"Address"));
    street_[0] = Field(form.get(), u"Street");
    street_[1] = Field(form.get(), u"Apartment, suite, etc.");
    street_[2] = Field(form.get(), u"Additional street line");
    AddField(form.get(), "city", u"City");
    AddField(form.get(), "region", u"State or region");
    AddField(form.get(), "postalCode", u"Postal code");
    form->AddChildView(std::make_unique<views::Label>(u"Country or region"));
    country_ = form->AddChildView(std::make_unique<views::Combobox>(&country_model_));
    country_->GetViewAccessibility().SetName(u"Country or region");
    form->AddChildView(std::make_unique<views::Label>(u"Contact"));
    AddField(form.get(), "phone", u"Phone");
    AddField(form.get(), "email", u"Email");
    scroll->SetContents(std::move(form));
    auto* actions = editor_->AddChildView(std::make_unique<views::View>());
    actions->SetLayoutManager(std::make_unique<views::BoxLayout>(
        views::BoxLayout::Orientation::kHorizontal, gfx::Insets(), 8));
    remove_ = Button(actions, u"Delete Address…",
                     base::BindRepeating(&AddressPanel::ConfirmDelete, base::Unretained(this)));
    Button(actions, u"Cancel", base::BindRepeating(&AddressPanel::ShowList, base::Unretained(this)));
    save_ = Button(actions, u"Save", base::BindRepeating(&AddressPanel::Save, base::Unretained(this)));
    editor_->SetVisible(false);
    SetContentsView(std::move(contents));
  }

  void Show(views::Widget* parent) {
    widget_ = std::make_unique<views::Widget>();
    auto params = GetDialogWidgetInitParams(this, nullptr, parent->GetNativeView(), {});
    params.ownership = views::Widget::InitParams::CLIENT_OWNS_WIDGET;
    params.native_widget = new views::DesktopNativeWidgetAura(widget_.get());
    widget_->Init(std::move(params));
    widget_->AddObserver(this);
    const HWND window = views::HWNDForWidget(widget_.get());
    if (window) ::SetWindowDisplayAffinity(window, WDA_EXCLUDEFROMCAPTURE);
    widget_->Show();
    Refresh();
  }

  void WidgetIsZombie(views::Widget* widget) override {
    widget->RemoveObserver(this);
    base::SingleThreadTaskRunner::GetCurrentDefault()->DeleteSoon(FROM_HERE, this);
  }

  void ContentsChanged(views::Textfield* sender, const std::u16string& text) override {
    Refresh();
  }

 private:
  struct AddressField {
    const char* name;
    raw_ptr<views::Textfield> input;
  };

  void AddField(views::View* parent, const char* name, std::u16string_view label) {
    fields_.push_back({name, Field(parent, label)});
  }

  void Status(std::u16string_view message) {
    status_->SetText(message);
    status_->SetVisible(!message.empty());
  }

  void Refresh() {
    std::optional<base::DictValue> response;
    const uint64_t login = session_.Run();
    if (login) {
      core_->ListAddresses(login, base::UTF16ToUTF8(search_->GetText()), &response,
          [](void* target, const uint8_t* bytes, size_t length) -> ohm_status_t {
            auto& result = *static_cast<std::optional<base::DictValue>*>(target);
            result = base::JSONReader::ReadDict(Bytes(bytes, length), base::JSON_PARSE_RFC);
            return result ? OHM_OK : OHM_INTERNAL_ERROR;
          });
    }
    auto contents = std::make_unique<views::View>();
    Stack(contents.get());
    Status(response ? u"" : u"Ohm couldn’t read your addresses.");
    if (response) {
      ReadCountries(*response);
      if (const auto* records = response->FindList("rows")) {
        if (records->empty() && !search_->GetText().empty())
          contents->AddChildView(std::make_unique<views::Label>(u"No matches"));
        for (const auto& value : *records) {
          const auto* item = value.GetIfDict();
          if (!item) continue;
          const auto* address = item->FindDict("record");
          const auto* revision = item->FindString("revision");
          const auto* title = item->FindString("title");
          const auto* detail = item->FindString("detail");
          int64_t version;
          if (!address || !revision || !title || !detail || !base::StringToInt64(*revision, &version)) continue;
          Button(contents.get(), base::UTF8ToUTF16(title->empty() ? "Address" : *title),
                 base::BindRepeating(&AddressPanel::Edit, base::Unretained(this), address->Clone(), version));
          if (!detail->empty()) contents->AddChildView(std::make_unique<views::Label>(base::UTF8ToUTF16(*detail)));
        }
      }
    }
    rows_->SetContents(std::move(contents));
  }

  void ReadCountries(const base::DictValue& response) {
    if (!country_codes_.empty()) return;
    country_codes_.push_back("");
    std::vector<ui::SimpleComboboxModel::Item> choices;
    choices.emplace_back(u"None");
    if (const auto* countries = response.FindList("countries")) {
      for (const auto& value : *countries) {
        const auto* country = value.GetIfDict();
        const auto* code = country ? country->FindString("code") : nullptr;
        const auto* name = country ? country->FindString("name") : nullptr;
        if (!code || !name) continue;
        country_codes_.push_back(*code);
        choices.emplace_back(base::UTF8ToUTF16(*name));
      }
    }
    country_model_.UpdateItemList(std::move(choices));
    if (const auto* code = response.FindString("defaultCountry")) default_country_ = *code;
  }

  void Add() {
    Edit(base::DictValue().Set("id", base::Uuid::GenerateRandomV4().AsLowercaseString())
                          .Set("country", default_country_), 0);
  }

  void Edit(const base::DictValue& record, int64_t revision) {
    if (!GetWidget()->IsActive()) return;
    const auto* id = record.FindString("id");
    if (!id) return;
    id_ = *id;
    revision_ = revision;
    const auto* label = record.FindString("label");
    SetTitle(revision == 0 ? u"New Address" : label && !label->empty() ? base::UTF8ToUTF16(*label) : u"Address");
    for (const auto& field : fields_) {
      const auto* text = record.FindString(field.name);
      field.input->SetText(text ? base::UTF8ToUTF16(*text) : u"");
    }
    const auto* lines = record.FindList("streetLines");
    for (size_t index = 0; index < street_.size(); ++index) {
      const auto* text = lines && index < lines->size() ? (*lines)[index].GetIfString() : nullptr;
      street_[index]->SetText(text ? base::UTF8ToUTF16(*text) : u"");
    }
    const auto* country = record.FindString("country");
    auto found = country ? std::ranges::find(country_codes_, *country) : country_codes_.end();
    if (!country_codes_.empty())
      country_->SetSelectedIndex(found != country_codes_.end() ? found - country_codes_.begin() : 0);
    confirming_ = false;
    Status(u"");
    list_->SetVisible(false);
    editor_->SetVisible(true);
    remove_->SetVisible(revision > 0);
    remove_->SetText(u"Delete Address…");
    save_->SetVisible(true);
    fields_.front().input->RequestFocus();
  }

  void Save() {
    if (!GetWidget()->IsActive()) return;
    const uint64_t login = session_.Run();
    if (!login) return;
    base::DictValue record;
    record.Set("id", id_);
    for (const auto& field : fields_) record.Set(field.name, base::UTF16ToUTF8(field.input->GetText()));
    base::ListValue lines;
    for (const auto& input : street_) lines.Append(base::UTF16ToUTF8(input->GetText()));
    record.Set("streetLines", std::move(lines));
    const size_t selected = country_->GetSelectedIndex().value_or(0);
    record.Set("country", selected < country_codes_.size() ? country_codes_[selected] : "");
    auto json = base::WriteJson(record);
    const auto status = json ? core_->SaveAddress(login, revision_, *json) : OHM_INTERNAL_ERROR;
    if (json) ::SecureZeroMemory(json->data(), json->size());
    if (status == OHM_OK) ShowList(); else Status(u"Ohm couldn’t save that address.");
  }

  void ConfirmDelete() {
    if (!GetWidget()->IsActive()) return;
    if (!confirming_) {
      confirming_ = true;
      Status(u"Delete Address?");
      remove_->SetText(u"Delete");
      save_->SetVisible(false);
      return;
    }
    const uint64_t login = session_.Run();
    const auto id = ParseGuid(id_);
    if (login && id && core_->DeleteAddress(login, *id, revision_) == OHM_OK) {
      ShowList();
    } else {
      Status(u"Ohm couldn’t save that address.");
    }
  }

  void ShowList() {
    for (const auto& field : fields_) field.input->SetText(u"");
    for (const auto& input : street_) input->SetText(u"");
    editor_->SetVisible(false);
    list_->SetVisible(true);
    SetTitle(u"Addresses");
    Refresh();
    search_->RequestFocus();
  }

  const raw_ptr<CoreLibrary> core_;
  LoginSessionLookup session_;
  ui::SimpleComboboxModel country_model_;
  std::vector<std::string> country_codes_;
  std::string default_country_;
  std::vector<AddressField> fields_;
  std::array<raw_ptr<views::Textfield>, 3> street_;
  raw_ptr<views::View> list_ = nullptr;
  raw_ptr<views::View> editor_ = nullptr;
  raw_ptr<views::ScrollView> rows_ = nullptr;
  raw_ptr<views::Textfield> search_ = nullptr;
  raw_ptr<views::Combobox> country_ = nullptr;
  raw_ptr<views::Label> status_ = nullptr;
  raw_ptr<views::MdTextButton> remove_ = nullptr;
  raw_ptr<views::MdTextButton> save_ = nullptr;
  std::string id_;
  int64_t revision_ = 0;
  bool confirming_ = false;
  std::unique_ptr<views::Widget> widget_;
};

// BrowserCardSettingsPane's masked list and its native, verified card editor.
class CardPanel final : public views::DialogDelegate,
                        public views::WidgetObserver,
                        public views::TextfieldController {
 public:
  CardPanel(CoreLibrary* core, LoginSessionLookup session)
      : core_(core), session_(std::move(session)), month_model_({}),
        year_model_({}), billing_model_({}) {
    SetTitle(u"Payment Cards");
    SetModalType(ui::mojom::ModalType::kWindow);
    set_use_custom_frame(false);
    SetButtons(static_cast<int>(ui::mojom::DialogButton::kCancel));
    SetButtonLabel(ui::mojom::DialogButton::kCancel, u"Close");

    auto contents = std::make_unique<views::View>();
    Stack(contents.get(), 16);
    contents->SetPreferredSize(gfx::Size(480, 520));
    status_ = contents->AddChildView(std::make_unique<views::Label>());
    status_->SetMultiLine(true);
    status_->SetVisible(false);

    list_ = contents->AddChildView(std::make_unique<views::View>());
    Stack(list_);
    search_ = Field(list_, u"Search payment cards");
    search_->SetPlaceholderText(u"Search payment cards");
    search_->SetController(this);
    rows_ = list_->AddChildView(std::make_unique<views::ScrollView>());
    rows_->ClipHeightTo(0, 340);
    Button(list_, u"Add Card", base::BindRepeating(&CardPanel::Add, base::Unretained(this)));

    editor_ = contents->AddChildView(std::make_unique<views::View>());
    Stack(editor_);
    nickname_ = Field(editor_, u"Nickname");
    nickname_->SetPlaceholderText(u"Everyday");
    cardholder_ = Field(editor_, u"Name on card");
    number_ = Field(editor_, u"Card number");
    number_->SetController(this);
    network_ = editor_->AddChildView(std::make_unique<views::Label>());
    network_->SetHorizontalAlignment(gfx::ALIGN_LEFT);
    editor_->AddChildView(std::make_unique<views::Label>(u"Expires"));
    auto* expiry = editor_->AddChildView(std::make_unique<views::View>());
    expiry->SetLayoutManager(std::make_unique<views::BoxLayout>(
        views::BoxLayout::Orientation::kHorizontal, gfx::Insets(), 8));
    month_ = Choice(expiry, u"Month", &month_model_);
    year_ = Choice(expiry, u"Year", &year_model_);
    billing_ = Choice(editor_, u"Billing address", &billing_model_);
    editor_->AddChildView(std::make_unique<views::Label>(u"Filling a card always asks for Windows Hello."));

    auto* actions = editor_->AddChildView(std::make_unique<views::View>());
    actions->SetLayoutManager(std::make_unique<views::BoxLayout>(
        views::BoxLayout::Orientation::kHorizontal, gfx::Insets(), 8));
    remove_ = Button(actions, u"Delete Card…",
                     base::BindRepeating(&CardPanel::ConfirmDelete, base::Unretained(this)));
    Button(actions, u"Cancel", base::BindRepeating(&CardPanel::ShowList, base::Unretained(this)));
    save_ = Button(actions, u"Save", base::BindRepeating(&CardPanel::Save, base::Unretained(this)));
    editor_->SetVisible(false);
    SetContentsView(std::move(contents));

    std::vector<ui::SimpleComboboxModel::Item> months;
    for (int month = 1; month <= 12; ++month)
      months.emplace_back((month < 10 ? u"0" : u"") + base::NumberToString16(month));
    month_model_.UpdateItemList(std::move(months));
  }

  void Show(views::Widget* parent) {
    widget_ = std::make_unique<views::Widget>();
    auto params = GetDialogWidgetInitParams(this, nullptr, parent->GetNativeView(), {});
    params.ownership = views::Widget::InitParams::CLIENT_OWNS_WIDGET;
    params.native_widget = new views::DesktopNativeWidgetAura(widget_.get());
    widget_->Init(std::move(params));
    widget_->AddObserver(this);
    const HWND window = views::HWNDForWidget(widget_.get());
    protected_ = window && ::SetWindowDisplayAffinity(window, WDA_EXCLUDEFROMCAPTURE);
    widget_->Show();
    Refresh();
  }

  void WidgetIsZombie(views::Widget* widget) override {
    widget->RemoveObserver(this);
    base::SingleThreadTaskRunner::GetCurrentDefault()->DeleteSoon(FROM_HERE, this);
  }

  void WindowClosing() override {
    weak_.InvalidateWeakPtrs();
    cancel_verification_.RunAndReset();
    ClearEditor();
    views::DialogDelegate::WindowClosing();
  }

  void OnWidgetActivationChanged(views::Widget* widget, bool active) override {
    if (!active && editor_->GetVisible()) {
      ClearEditor();
      widget->Close();
    }
    if (active) OpenVerified();
  }

  void ContentsChanged(views::Textfield* sender, const std::u16string& text) override {
    if (sender == search_) Refresh();
    if (sender == number_) ValidateNumber();
  }

 private:
  struct Selection {
    engine::Guid id;
    int64_t revision;
  };

  static views::Combobox* Choice(views::View* parent, std::u16string_view name,
                                 ui::SimpleComboboxModel* model) {
    auto* column = parent->AddChildView(std::make_unique<views::View>());
    Stack(column);
    auto* label = column->AddChildView(std::make_unique<views::Label>(name));
    label->SetHorizontalAlignment(gfx::ALIGN_LEFT);
    auto* choice = column->AddChildView(std::make_unique<views::Combobox>(model));
    choice->GetViewAccessibility().SetName(std::u16string(name));
    return choice;
  }

  static ohm_status_t ReadJson(void* target, const uint8_t* bytes, size_t size) {
    auto& response = *static_cast<std::optional<base::DictValue>*>(target);
    response = base::JSONReader::ReadDict(Bytes(bytes, size), base::JSON_PARSE_RFC);
    return response ? OHM_OK : OHM_INVALID_MESSAGE;
  }

  void Status(std::u16string_view message) {
    status_->SetText(message);
    status_->SetVisible(!message.empty());
  }

  void Refresh() {
    const uint64_t login = session_.Run();
    std::optional<base::DictValue> response;
    if (login) core_->ListCards(login, base::UTF16ToUTF8(search_->GetText()), &response, ReadJson);
    auto contents = std::make_unique<views::View>();
    Stack(contents.get());
    Status(response ? u"" : u"Ohm couldn’t read your payment cards.");
    if (response) {
      ReadBilling(*response);
      if (const auto* records = response->FindList("rows")) {
        if (records->empty() && !search_->GetText().empty())
          contents->AddChildView(std::make_unique<views::Label>(u"No matches"));
        for (const auto& value : *records) {
          const auto* record = value.GetIfDict();
          if (!record) continue;
          const auto* title = record->FindString("title");
          const auto* detail = record->FindString("detail");
          const auto* spelling = record->FindString("id");
          const auto id = spelling ? ParseGuid(*spelling) : std::nullopt;
          const auto* revision = record->FindString("revision");
          int64_t version = 0;
          if (!id || !title || !detail || !revision || !base::StringToInt64(*revision, &version)) continue;
          Button(contents.get(), base::UTF8ToUTF16(*title + "\n" + *detail),
                 base::BindRepeating(&CardPanel::VerifyOpen, base::Unretained(this), Selection{*id, version},
                                     base::UTF8ToUTF16(*title)));
        }
      }
    }
    rows_->SetContents(std::move(contents));
  }

  void ReadBilling(const base::DictValue& list) {
    billing_ids_ = {""};
    std::vector<ui::SimpleComboboxModel::Item> choices;
    choices.emplace_back(u"None");
    if (const auto* addresses = list.FindList("addresses")) {
      for (const auto& value : *addresses) {
        const auto* entry = value.GetIfDict();
        const auto* id = entry ? entry->FindString("id") : nullptr;
        const auto* label = entry ? entry->FindString("label") : nullptr;
        if (!id || !label) continue;
        billing_ids_.push_back(*id);
        choices.emplace_back(base::UTF8ToUTF16(*label));
      }
    }
    billing_model_.UpdateItemList(std::move(choices));
  }

  void VerifyOpen(Selection selection, const std::u16string& title) {
    if (!CanEdit() || pending_) return;
    pending_ = selection;
    cancel_verification_ = VerifyPasswordFile(widget_.get(), u"Authenticate to show " + title + u".",
        base::BindOnce(&CardPanel::AfterVerification, weak_.GetWeakPtr()));
  }

  void AfterVerification(bool verified) {
    cancel_verification_.RunAndReset();
    if (!verified) {
      pending_.reset();
      return;
    }
    verified_ = true;
    OpenVerified();
  }

  void OpenVerified() {
    if (!verified_ || !pending_ || !CanEdit()) return;
    const auto selection = *std::exchange(pending_, std::nullopt);
    verified_ = false;
    std::optional<base::DictValue> record;
    const auto login = session_.Run();
    if (!login || core_->ReadCard(login, selection.id, selection.revision, &record, ReadJson) != OHM_OK || !record) {
      Status(u"Ohm couldn’t read that card.");
      return;
    }
    Edit(*record, selection.revision);
    if (auto* number = record->FindString("number"))
      ::SecureZeroMemory(number->data(), number->size());
  }

  bool CanEdit() {
    if (!widget_->IsActive()) return false;
    if (!protected_) Status(u"Ohm couldn’t protect the card editor.");
    return protected_;
  }

  void Add() {
    if (!CanEdit() || pending_) return;
    Edit(base::DictValue().Set("id", base::Uuid::GenerateRandomV4().AsLowercaseString()), 0);
  }

  void Edit(const base::DictValue& record, int64_t revision) {
    const auto* id = record.FindString("id");
    if (!id) return;
    id_ = *id;
    revision_ = revision;
    const auto write = [&record](views::Textfield* field, std::string_view key) {
      const auto* value = record.FindString(key);
      auto text = value ? base::UTF8ToUTF16(*value) : std::u16string();
      field->SetText(text);
      ::SecureZeroMemory(text.data(), text.size() * sizeof(char16_t));
    };
    write(nickname_, "nickname");
    write(cardholder_, "cardholder");
    write(number_, "number");
    SetTitle(std::u16string(revision == 0 ? u"New Card" : nickname_->GetText().empty() ? u"Card" : nickname_->GetText()));
    base::Time::Exploded now;
    base::Time::Now().LocalExplode(&now);
    const int year = record.FindInt("expiryYear").value_or(now.year + 2);
    first_year_ = std::min(now.year, year);
    std::vector<ui::SimpleComboboxModel::Item> years;
    for (int value = first_year_; value <= std::max(now.year + 15, year); ++value)
      years.emplace_back(base::NumberToString16(value));
    year_model_.UpdateItemList(std::move(years));
    year_->SetSelectedIndex(year - first_year_);
    month_->SetSelectedIndex(record.FindInt("expiryMonth").value_or(1) - 1);
    const auto* billing = record.FindString("billingAddressId");
    const auto index = billing ? std::ranges::find(billing_ids_, *billing) : billing_ids_.end();
    billing_->SetSelectedIndex(index == billing_ids_.end() ? 0 : index - billing_ids_.begin());

    confirming_ = false;
    Status(u"");
    list_->SetVisible(false);
    editor_->SetVisible(true);
    remove_->SetVisible(revision > 0);
    remove_->SetText(u"Delete Card…");
    save_->SetVisible(true);
    ValidateNumber();
    nickname_->RequestFocus();
  }

  void ValidateNumber() {
    const uint64_t login = session_.Run();
    std::optional<base::DictValue> details;
    auto text = base::UTF16ToUTF8(number_->GetText());
    if (login && !text.empty()) core_->CardDetails(login, text, &details, ReadJson);
    ::SecureZeroMemory(text.data(), text.size());
    const auto* network = details ? details->FindString("network") : nullptr;
    network_->SetVisible(network && !network->empty());
    network_->SetText(network ? u"Network: " + base::UTF8ToUTF16(*network) : u"");
    save_->SetEnabled(details && details->FindBool("isValid").value_or(false));
  }

  void Save() {
    const uint64_t login = session_.Run();
    if (!login || !CanEdit() || !save_->GetEnabled()) return;
    const size_t billing = billing_->GetSelectedIndex().value_or(0);
    base::DictValue record;
    record.Set("id", id_);
    record.Set("nickname", base::UTF16ToUTF8(nickname_->GetText()));
    record.Set("cardholder", base::UTF16ToUTF8(cardholder_->GetText()));
    record.Set("number", base::UTF16ToUTF8(number_->GetText()));
    record.Set("expiryMonth", static_cast<int>(month_->GetSelectedIndex().value_or(0)) + 1);
    record.Set("expiryYear", first_year_ + static_cast<int>(year_->GetSelectedIndex().value_or(0)));
    record.Set("billingAddressId", billing && billing < billing_ids_.size() ? base::Value(billing_ids_[billing]) : base::Value());
    auto json = base::WriteJson(record);
    if (auto* number = record.FindString("number")) ::SecureZeroMemory(number->data(), number->size());
    const auto status = json ? core_->SaveCard(login, revision_, *json) : OHM_INTERNAL_ERROR;
    if (json) ::SecureZeroMemory(json->data(), json->size());
    if (status == OHM_OK) ShowList(); else Status(u"Ohm couldn’t save that card.");
  }

  void ConfirmDelete() {
    if (!CanEdit()) return;
    if (!confirming_) {
      confirming_ = true;
      Status(u"Delete Card?");
      remove_->SetText(u"Delete");
      save_->SetVisible(false);
      return;
    }
    const uint64_t login = session_.Run();
    const auto id = ParseGuid(id_);
    if (login && id && core_->DeleteCard(login, *id, revision_) == OHM_OK) {
      ShowList();
    } else {
      Status(u"Ohm couldn’t save that card.");
    }
  }

  void ShowList() {
    ClearEditor();
    editor_->SetVisible(false);
    list_->SetVisible(true);
    SetTitle(u"Payment Cards");
    Refresh();
    search_->RequestFocus();
  }

  void ClearEditor() {
    nickname_->SetText(u"");
    cardholder_->SetText(u"");
    number_->SetText(u"");
    number_->ClearEditHistory();
  }

  const raw_ptr<CoreLibrary> core_;
  LoginSessionLookup session_;
  ui::SimpleComboboxModel month_model_;
  ui::SimpleComboboxModel year_model_;
  ui::SimpleComboboxModel billing_model_;
  std::vector<std::string> billing_ids_;
  raw_ptr<views::View> list_ = nullptr;
  raw_ptr<views::View> editor_ = nullptr;
  raw_ptr<views::Label> status_ = nullptr;
  raw_ptr<views::Label> network_ = nullptr;
  raw_ptr<views::ScrollView> rows_ = nullptr;
  raw_ptr<views::Textfield> search_ = nullptr;
  raw_ptr<views::Textfield> nickname_ = nullptr;
  raw_ptr<views::Textfield> cardholder_ = nullptr;
  raw_ptr<views::Textfield> number_ = nullptr;
  raw_ptr<views::Combobox> month_ = nullptr;
  raw_ptr<views::Combobox> year_ = nullptr;
  raw_ptr<views::Combobox> billing_ = nullptr;
  raw_ptr<views::MdTextButton> remove_ = nullptr;
  raw_ptr<views::MdTextButton> save_ = nullptr;
  int first_year_ = 0;
  int64_t revision_ = 0;
  std::string id_;
  bool protected_ = false;
  bool confirming_ = false;
  bool verified_ = false;
  std::optional<Selection> pending_;
  base::ScopedClosureRunner cancel_verification_;
  std::unique_ptr<views::Widget> widget_;
  base::WeakPtrFactory<CardPanel> weak_{this};
};

}  // namespace

base::ScopedClosureRunner ShowHttpAuthenticationPanel(
    views::Widget* parent, const std::u16string& origin, const std::u16string& realm,
    bool secure, bool retry, const std::u16string& saving_space, HttpAuthenticationAnswer answer) {
  return (new HttpAuthenticationPanel(origin, realm, secure, retry, saving_space, std::move(answer)))->Show(parent);
}

void ShowPasswordPanel(views::Widget* parent,
                       CoreLibrary* core,
                       LoginSessionLookup session,
                       PasswordAction action,
                       std::string selection,
                       LoginActionDone done) {
  // The widget's close releases the panel through WidgetIsZombie.
  auto* panel = new PasswordPanel(core, std::move(session), action,
                                  std::move(selection), std::move(done));
  panel->Show(parent);
}

void ShowCardPanel(views::Widget* parent, CoreLibrary* core, LoginSessionLookup session) {
  (new CardPanel(core, std::move(session)))->Show(parent);
}

void ShowAddressPanel(views::Widget* parent, CoreLibrary* core, LoginSessionLookup session) {
  (new AddressPanel(core, std::move(session)))->Show(parent);
}

base::ScopedClosureRunner ShowImportPasswordComparison(
    views::Widget* parent, CoreLibrary* core, LoginSessionLookup session,
    const engine::Guid& review, int account_row, LoginActionDone done) {
  auto* panel = new PasswordPanel(core, std::move(session), PasswordAction::kCompareImport, {},
                                  std::move(done), ImportPasswordComparison{review, account_row});
  auto close = panel->CancelOnRelease();
  panel->Show(parent);
  return close;
}

base::ScopedClosureRunner VerifyPasswordFile(views::Widget* parent, const std::u16string& reason,
                                               base::OnceCallback<void(bool)> done) {
  if (!parent || !parent->IsActive()) {
    base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(FROM_HERE, base::BindOnce(std::move(done), false));
    return {};
  }
  auto pending = Verify(views::HWNDForWidget(parent), reason, std::move(done));
  if (!pending) return {};
  return base::ScopedClosureRunner(base::BindOnce([](Microsoft::WRL::ComPtr<VerificationOperation> pending) {
    Microsoft::WRL::ComPtr<ABI::Windows::Foundation::IAsyncInfo> info;
    if (SUCCEEDED(pending.As(&info))) info->Cancel();
  }, std::move(pending)));
}

bool HasProtectedPasswordClipboard() {
  return ProtectedClipboard::HasCopy();
}

void ClearProtectedPasswordClipboard() {
  ProtectedClipboard::Get().ClearForShutdown();
}

}  // namespace ohm
