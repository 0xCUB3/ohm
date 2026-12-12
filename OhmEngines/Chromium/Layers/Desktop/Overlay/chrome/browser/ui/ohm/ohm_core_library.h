#ifndef CHROME_BROWSER_UI_OHM_OHM_CORE_LIBRARY_H_
#define CHROME_BROWSER_UI_OHM_OHM_CORE_LIBRARY_H_

#include <cstdint>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include "base/files/file_path.h"
#include "base/native_library.h"
#include "chrome/browser/ui/ohm/ohm_engine.h"
#include "chrome/browser/ui/ohm/ohm_engine_contract.h"

namespace ohm {

// What a call into the core answered: its status and the bytes it returned,
// the contract wire format the interface reads.
struct CoreReply {
  ohm_status_t status = OHM_INTERNAL_ERROR;
  std::vector<uint8_t> bytes;
};

// The version of the saved login delivered to the renderer.
struct LoginFillRevision {
  engine::Guid id;
  engine::Guid owner;
  int64_t revision;
};

// A synchronous native recipient of the chosen form and UTF-8 field values.
// The byte spans belong to the core and are valid only during the call.
using LoginFillSink = ohm_status_t(OHM_CALL*)(
    void*, const uint8_t*, size_t, int32_t, int32_t, const uint8_t*, size_t,
    int32_t, const uint8_t*, size_t, const int32_t*, size_t, const uint8_t*,
    const uint8_t*, int64_t, int32_t);

using LoginFillWithRevisionSink = ohm_status_t(OHM_CALL*)(
    void*, const uint8_t*, size_t, int32_t, int32_t, const uint8_t*, size_t,
    int32_t, const uint8_t*, size_t, const int32_t*, size_t, const uint8_t*,
    const uint8_t*, int64_t);

using GeneratedPasswordSink = ohm_status_t(OHM_CALL*)(void*, const uint8_t*, size_t);
using AddressFillSink = ohm_status_t(OHM_CALL*)(
    void*, const uint8_t*, size_t, int32_t, int32_t, const uint8_t*, size_t);

using LoginRecordSink = ohm_status_t(OHM_CALL*)(
    void*, const uint8_t*, size_t, const uint8_t*, size_t, const uint8_t*, size_t,
    const uint8_t*, size_t, const uint8_t*, size_t, int32_t);
using LegacyLoginRecordSink = ohm_status_t(OHM_CALL*)(
    void*, const uint8_t*, size_t, const uint8_t*, size_t, const uint8_t*, size_t,
    const uint8_t*, size_t, const uint8_t*, size_t);

enum class LoginLifecycle : int32_t { kClear, kNavigation, kDispose };

// The native core, OhmKernel.Native, which ships beside the engine rather than
// in it: the desktop shell loads it at run time, so the engine never links a
// particular build of the core and a core change needs no new engine.
class CoreLibrary {
 public:
  // Loads the library at `path`, or nothing when it is missing or speaks
  // another ABI.
  static std::unique_ptr<CoreLibrary> Load(const base::FilePath& path);

  CoreLibrary(const CoreLibrary&) = delete;
  CoreLibrary& operator=(const CoreLibrary&) = delete;
  ~CoreLibrary();

  CoreReply Create(const std::vector<uint8_t>& fingerprint, const std::vector<uint8_t>& configuration,
                   uint64_t* app);
  CoreReply Dispatch(uint64_t app, const std::vector<uint8_t>& intent);
  // Discards a removed transient frame's workspace, even without its UI.
  CoreReply FrameRemoved(uint64_t app, const std::string& window);
  CoreReply HandoffPage(uint64_t app, const std::string& page, const std::string& source,
                        const std::string& destination, bool commit);
  CoreReply Query(uint64_t app, const std::vector<uint8_t>& query);
  bool EnableFilterDownloads(uint64_t app, bool protects_scriptlets);
  CoreReply DueFilterDownloads(uint64_t app);
  CoreReply FinishFilterDownload(uint64_t app, const engine::Bytes& result);
  // The core's embedded source, with debug hooks off. Native callers install
  // it directly; the interface never supplies a script.
  std::string BridgeSource(std::string_view name);
  uint64_t OpenLogin(uint64_t app,
                     const engine::Guid& window,
                     const base::FilePath& profile);
  using HttpAuthSink = ohm_status_t(OHM_CALL*)(
      void*, const uint8_t*, size_t, const uint8_t*, size_t);
  bool HasHttpAuthentication() const;
  std::optional<std::string> BeginHttpAuthentication(uint64_t login, const engine::Bytes& challenge,
                                                     void* target, HttpAuthSink receive);
  void SubmitHttpAuthentication(uint64_t login, const engine::Guid& page,
                                std::string_view username, std::string_view password);
  void FinishHttpAuthentication(uint64_t login, const engine::Guid& page, bool succeeded);
  CoreReply ReportLogin(uint64_t login,
                        const engine::Bytes& context,
                        std::string_view body);
  ohm_status_t ChooseLogin(uint64_t login,
                            const engine::Bytes& context,
                            const engine::Guid& choice,
                            void* sink_context,
                            LoginFillSink sink,
                            AddressFillSink address_sink,
                            bool card_verified);
  bool HasCards() const;
  ohm_status_t ListCards(uint64_t login, std::string_view search,
                           void* target, GeneratedPasswordSink receive);
  ohm_status_t ReadCard(uint64_t login, const engine::Guid& id, int64_t revision,
                          void* target, GeneratedPasswordSink receive);
  ohm_status_t CardDetails(uint64_t login, std::string_view number,
                             void* target, GeneratedPasswordSink receive);
  ohm_status_t SaveCard(uint64_t login, int64_t revision, std::string_view record);
  ohm_status_t DeleteCard(uint64_t login, const engine::Guid& id, int64_t revision);
  bool HasAddresses() const;
  ohm_status_t ListAddresses(uint64_t login, std::string_view search,
                               void* target, GeneratedPasswordSink receive);
  ohm_status_t SaveAddress(uint64_t login, int64_t revision, std::string_view record);
  ohm_status_t DeleteAddress(uint64_t login, const engine::Guid& id, int64_t revision);
  void ConfirmLoginFill(uint64_t login,
                        const engine::Bytes& context,
                        const LoginFillRevision& version);
  void UpdateLogin(uint64_t login, LoginLifecycle change);
  bool HasLoginManagement() const;
  std::optional<std::string> LoginUnlockName(uint64_t login, const engine::Guid& space,
                                            const engine::Guid& request);
  bool AttestLoginUnlock(uint64_t login, const engine::Guid& space, const engine::Guid& request);
  CoreReply ListLogins(uint64_t login, const engine::Guid& space, std::string_view filter);
  ohm_status_t GeneratePassword(uint64_t login, void* target, GeneratedPasswordSink sink);
  ohm_status_t ReadLogin(uint64_t login, std::string_view selection, void* target, LoginRecordSink sink);
  using LoginCodeSink = ohm_status_t(OHM_CALL*)(
      void*, const uint8_t*, size_t, const uint8_t*, size_t, int32_t);
  bool HasLoginCodes() const;
  ohm_status_t ReadLoginCode(uint64_t login, std::string_view selection,
                               std::optional<std::string_view> preview,
                               void* target, LoginCodeSink sink);
  ohm_status_t SaveLogin(uint64_t login, std::string_view selection,
                           std::string_view site, std::string_view username, std::string_view password,
                           std::string_view notes, std::string_view additional_sites,
                           std::optional<std::string_view> code);
  ohm_status_t RemoveLogins(uint64_t login, std::string_view selection);
  ohm_status_t MoveLogins(uint64_t login, std::string_view selection);
  bool HasLoginFiles() const;
  CoreReply LoginFileSpace(uint64_t login, const engine::Guid& space, bool importing);
  ohm_status_t ExportLogins(uint64_t login, const engine::Guid& space, const engine::Guid& profile,
                             std::string_view selection, void* target, GeneratedPasswordSink sink);
  CoreReply PreviewLoginImport(uint64_t login, const engine::Guid& space,
                              const engine::Guid& profile, std::string_view contents);
  using ImportPasswordSink = ohm_status_t(OHM_CALL*)(
      void*, int32_t, int32_t, const uint8_t*, size_t);
  ohm_status_t CompareLoginImport(uint64_t login, const engine::Guid& review,
                                   int account_row, void* target, ImportPasswordSink sink);
  CoreReply CommitLoginImport(uint64_t login, const engine::Guid& review, std::string_view rows);
  void CancelLoginImport(uint64_t login);
  CoreReply Drain(uint64_t app);
  ohm_status_t EndTurn(uint64_t app);
  ohm_status_t SetWake(uint64_t app, ohm_wake_t wake, void* context);
  CoreReply RegisterEngine(uint64_t app, const std::vector<uint8_t>& fingerprint,
                           const std::vector<uint8_t>& registration, const ohm_engine_binding_t& binding,
                           uint64_t* engine);
  // Puts the recovery checkpoint the last good launch kept in place of the
  // session file in `configuration`'s storage directory, which no app may
  // have open (ohm_app_restore). A core that exports no restore answers
  // OHM_INTERNAL_ERROR.
  CoreReply Restore(const std::vector<uint8_t>& fingerprint, const std::vector<uint8_t>& configuration);
  // Saves any accepted revision still pending and closes the session file
  // (ohm_app_destroy), once the wake callback is cleared. A core that
  // exports no destroy keeps the app.
  ohm_status_t Destroy(uint64_t app);

 private:
  CoreLibrary() = default;

  // The bytes `buffer` holds, copied, after which the core frees it.
  std::vector<uint8_t> Take(ohm_buffer_t& buffer);

  base::NativeLibrary library_ = nullptr;
  uint32_t (OHM_CALL* abi_version_)() = nullptr;
  ohm_status_t (OHM_CALL* create_)(const uint8_t*, size_t, const uint8_t*, size_t, uint64_t*, ohm_buffer_t*) = nullptr;
  ohm_status_t (OHM_CALL* dispatch_)(uint64_t, const uint8_t*, size_t, ohm_buffer_t*) = nullptr;
  ohm_status_t (OHM_CALL* query_)(uint64_t, const uint8_t*, size_t, ohm_buffer_t*) = nullptr;
  ohm_status_t (OHM_CALL* drain_)(uint64_t, ohm_buffer_t*) = nullptr;
  ohm_status_t (OHM_CALL* end_turn_)(uint64_t) = nullptr;
  ohm_status_t (OHM_CALL* set_wake_)(uint64_t, ohm_wake_t, void*) = nullptr;
  void (OHM_CALL* buffer_free_)(ohm_buffer_t*) = nullptr;
  ohm_status_t (OHM_CALL* engine_register_)(uint64_t, const uint8_t*, size_t, const uint8_t*, size_t,
                                                const ohm_engine_binding_t*, uint64_t*, ohm_buffer_t*) = nullptr;
  // Exports an older core may lack, which the shell does without.
  ohm_status_t (OHM_CALL* restore_)(const uint8_t*, size_t, const uint8_t*, size_t, ohm_buffer_t*) = nullptr;
  ohm_status_t (OHM_CALL* destroy_)(uint64_t) = nullptr;
  ohm_status_t (OHM_CALL* frame_removed_)(uint64_t, const char*, ohm_buffer_t*) = nullptr;
  ohm_status_t (OHM_CALL* handoff_page_)(uint64_t, const char*, const char*, const char*,
                                           int32_t, ohm_buffer_t*) = nullptr;
  ohm_status_t (OHM_CALL* enable_filter_downloads_)(uint64_t, int32_t) = nullptr;
  ohm_status_t (OHM_CALL* due_filter_downloads_)(uint64_t, ohm_buffer_t*) = nullptr;
  ohm_status_t (OHM_CALL* finish_filter_download_)(uint64_t, const uint8_t*, size_t, ohm_buffer_t*) = nullptr;
  ohm_status_t (OHM_CALL* bridge_source_)(const uint8_t*, size_t, ohm_buffer_t*) = nullptr;
  ohm_status_t(OHM_CALL* login_open_)(
      uint64_t, const uint8_t*, const uint8_t*, size_t, uint64_t*) = nullptr;
  decltype(login_open_) login_open_with_cards_ = nullptr;
  decltype(login_open_) login_open_with_http_auth_ = nullptr;
  ohm_status_t(OHM_CALL* login_choose_with_cards_)(
      uint64_t, const uint8_t*, size_t, const uint8_t*, void*, LoginFillSink,
      AddressFillSink, int32_t) = nullptr;
  ohm_status_t(OHM_CALL* card_list_)(
      uint64_t, const uint8_t*, size_t, void*, GeneratedPasswordSink) = nullptr;
  ohm_status_t(OHM_CALL* card_read_)(
      uint64_t, const uint8_t*, int64_t, void*, GeneratedPasswordSink) = nullptr;
  decltype(card_list_) card_details_ = nullptr;
  ohm_status_t(OHM_CALL* card_save_)(uint64_t, int64_t, const uint8_t*, size_t) = nullptr;
  ohm_status_t(OHM_CALL* card_delete_)(uint64_t, const uint8_t*, int64_t) = nullptr;
  ohm_status_t(OHM_CALL* http_auth_begin_)(
      uint64_t, const uint8_t*, size_t, ohm_buffer_t*, void*, HttpAuthSink) = nullptr;
  ohm_status_t(OHM_CALL* http_auth_submit_)(
      uint64_t, const uint8_t*, const uint8_t*, size_t, const uint8_t*, size_t) = nullptr;
  ohm_status_t(OHM_CALL* http_auth_finish_)(uint64_t, const uint8_t*, int32_t) = nullptr;
  decltype(login_open_) login_open_with_addresses_ = nullptr;
  ohm_status_t(OHM_CALL* login_choose_with_addresses_)(
      uint64_t, const uint8_t*, size_t, const uint8_t*, void*, LoginFillSink, AddressFillSink) = nullptr;
  ohm_status_t(OHM_CALL* address_list_)(
      uint64_t, const uint8_t*, size_t, void*, GeneratedPasswordSink) = nullptr;
  ohm_status_t(OHM_CALL* address_save_)(uint64_t, int64_t, const uint8_t*, size_t) = nullptr;
  ohm_status_t(OHM_CALL* address_delete_)(uint64_t, const uint8_t*, int64_t) = nullptr;
  ohm_status_t(OHM_CALL* login_report_)(uint64_t, const uint8_t*, size_t,
                                           const uint8_t*, size_t,
                                           ohm_buffer_t*) = nullptr;
  ohm_status_t(OHM_CALL* login_choose_)(uint64_t, const uint8_t*, size_t,
                                           const uint8_t*, void*,
                                           LoginFillSink) = nullptr;
  ohm_status_t(OHM_CALL* login_choose_with_revision_)(
      uint64_t, const uint8_t*, size_t, const uint8_t*, void*, LoginFillWithRevisionSink) = nullptr;
  ohm_status_t(OHM_CALL* login_confirm_fill_)(
      uint64_t, const uint8_t*, size_t, const uint8_t*, const uint8_t*, int64_t) = nullptr;
  ohm_status_t(OHM_CALL* login_lifecycle_)(uint64_t, int32_t) = nullptr;
  ohm_status_t(OHM_CALL* login_unlock_name_)(
      uint64_t, const uint8_t*, const uint8_t*, ohm_buffer_t*) = nullptr;
  ohm_status_t(OHM_CALL* login_unlock_attest_)(uint64_t, const uint8_t*, const uint8_t*) = nullptr;
  ohm_status_t(OHM_CALL* login_list_)(
      uint64_t, const uint8_t*, const uint8_t*, size_t, ohm_buffer_t*) = nullptr;
  ohm_status_t(OHM_CALL* login_generate_)(uint64_t, void*, GeneratedPasswordSink) = nullptr;
  ohm_status_t(OHM_CALL* login_read_)(
      uint64_t, const uint8_t*, size_t, void*, LegacyLoginRecordSink) = nullptr;
  ohm_status_t(OHM_CALL* login_read_with_capabilities_)(
      uint64_t, const uint8_t*, size_t, void*, LoginRecordSink) = nullptr;
  ohm_status_t(OHM_CALL* login_save_)(
      uint64_t, const uint8_t*, size_t, const uint8_t*, size_t, const uint8_t*,
      size_t, const uint8_t*, size_t, const uint8_t*, size_t, const uint8_t*, size_t) = nullptr;
  ohm_status_t(OHM_CALL* login_save_code_)(
      uint64_t, const uint8_t*, size_t, const uint8_t*, size_t, const uint8_t*,
      size_t, const uint8_t*, size_t, const uint8_t*, size_t, const uint8_t*,
      size_t, const uint8_t*, size_t) = nullptr;
  ohm_status_t(OHM_CALL* login_read_code_)(
      uint64_t, const uint8_t*, size_t, const uint8_t*, size_t,
      void*, LoginCodeSink) = nullptr;
  ohm_status_t(OHM_CALL* login_remove_)(uint64_t, const uint8_t*, size_t) = nullptr;
  ohm_status_t(OHM_CALL* login_move_)(uint64_t, const uint8_t*, size_t) = nullptr;
  ohm_status_t(OHM_CALL* login_file_space_)(uint64_t, const uint8_t*, int, ohm_buffer_t*) = nullptr;
  ohm_status_t(OHM_CALL* login_export_)(uint64_t, const uint8_t*, const uint8_t*, const uint8_t*,
                                           size_t, void*, GeneratedPasswordSink) = nullptr;
  ohm_status_t(OHM_CALL* login_import_preview_)(uint64_t, const uint8_t*, const uint8_t*,
                                                   const uint8_t*, size_t, ohm_buffer_t*) = nullptr;
  ohm_status_t(OHM_CALL* login_import_commit_)(uint64_t, const uint8_t*, const uint8_t*,
                                                  size_t, ohm_buffer_t*) = nullptr;
  void(OHM_CALL* login_import_cancel_)(uint64_t) = nullptr;
  ohm_status_t(OHM_CALL* login_import_compare_)(
      uint64_t, const uint8_t*, int32_t, void*, ImportPasswordSink) = nullptr;
};

}  // namespace ohm

#endif  // CHROME_BROWSER_UI_OHM_OHM_CORE_LIBRARY_H_
