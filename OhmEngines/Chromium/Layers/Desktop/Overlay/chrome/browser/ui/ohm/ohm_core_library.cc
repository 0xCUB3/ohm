#include "chrome/browser/ui/ohm/ohm_core_library.h"

#include <memory>

#include "base/logging.h"

namespace ohm {

namespace {

template <typename Function>
bool Resolve(base::NativeLibrary library, const char* name, Function* function) {
  *function = reinterpret_cast<Function>(base::GetFunctionPointerFromNativeLibrary(library, name));
  if (!*function) LOG(ERROR) << "The native core exports no " << name;
  return *function != nullptr;
}

}  // namespace

// static
std::unique_ptr<CoreLibrary> CoreLibrary::Load(const base::FilePath& path) {
  base::NativeLibraryLoadError error;
  base::NativeLibrary library = base::LoadNativeLibrary(path, &error);
  if (!library) {
    LOG(ERROR) << "Cannot load the native core at " << path << ": " << error.ToString();
    return nullptr;
  }
  std::unique_ptr<CoreLibrary> core(new CoreLibrary());
  core->library_ = library;
  const bool resolved = Resolve(library, "ohm_core_abi_version", &core->abi_version_) &&
                        Resolve(library, "ohm_app_create", &core->create_) &&
                        Resolve(library, "ohm_app_dispatch", &core->dispatch_) &&
                        Resolve(library, "ohm_app_query", &core->query_) &&
                        Resolve(library, "ohm_app_drain", &core->drain_) &&
                        Resolve(library, "ohm_app_end_turn", &core->end_turn_) &&
                        Resolve(library, "ohm_app_set_wake", &core->set_wake_) &&
                        Resolve(library, "ohm_buffer_free", &core->buffer_free_) &&
                        Resolve(library, "ohm_engine_register", &core->engine_register_);
  if (!resolved) return nullptr;
  core->restore_ = reinterpret_cast<decltype(core->restore_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_app_restore"));
  core->destroy_ = reinterpret_cast<decltype(core->destroy_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_app_destroy"));
  core->frame_removed_ = reinterpret_cast<decltype(core->frame_removed_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_desktop_frame_removed"));
  core->handoff_page_ = reinterpret_cast<decltype(core->handoff_page_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_desktop_handoff_page_v1"));
  core->bridge_source_ = reinterpret_cast<decltype(core->bridge_source_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_bridge_source_v1"));
  core->login_unlock_name_ = reinterpret_cast<decltype(core->login_unlock_name_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_unlock_name_v1"));
  core->login_unlock_attest_ = reinterpret_cast<decltype(core->login_unlock_attest_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_unlock_attest_v1"));
  core->login_list_ = reinterpret_cast<decltype(core->login_list_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_list_v1"));
  core->login_generate_ = reinterpret_cast<decltype(core->login_generate_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_generate_v1"));
  core->login_read_ = reinterpret_cast<decltype(core->login_read_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_read_v2"));
  core->login_read_with_capabilities_ =
      reinterpret_cast<decltype(core->login_read_with_capabilities_)>(
          base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_read_v3"));
  core->login_save_ = reinterpret_cast<decltype(core->login_save_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_save_v2"));
  core->login_save_code_ = reinterpret_cast<decltype(core->login_save_code_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_save_v3"));
  core->login_read_code_ = reinterpret_cast<decltype(core->login_read_code_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_code_v1"));
  core->login_remove_ = reinterpret_cast<decltype(core->login_remove_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_remove_v1"));
  core->login_move_ = reinterpret_cast<decltype(core->login_move_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_move_v1"));
  core->login_file_space_ = reinterpret_cast<decltype(core->login_file_space_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_file_space_v1"));
  core->login_export_ = reinterpret_cast<decltype(core->login_export_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_export_v1"));
  core->login_import_preview_ = reinterpret_cast<decltype(core->login_import_preview_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_import_preview_v1"));
  core->login_import_commit_ = reinterpret_cast<decltype(core->login_import_commit_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_import_commit_v1"));
  core->login_import_cancel_ = reinterpret_cast<decltype(core->login_import_cancel_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_import_cancel_v1"));
  core->login_import_compare_ = reinterpret_cast<decltype(core->login_import_compare_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_import_compare_v1"));
  core->login_open_ = reinterpret_cast<decltype(core->login_open_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_open_v1"));
  core->login_open_with_cards_ = reinterpret_cast<decltype(core->login_open_with_cards_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_open_v3"));
  core->login_choose_with_cards_ = reinterpret_cast<decltype(core->login_choose_with_cards_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_choose_v6"));
  core->card_list_ = reinterpret_cast<decltype(core->card_list_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_cards_list_v1"));
  core->card_read_ = reinterpret_cast<decltype(core->card_read_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_card_read_v1"));
  core->card_details_ = reinterpret_cast<decltype(core->card_details_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_card_details_v1"));
  core->card_save_ = reinterpret_cast<decltype(core->card_save_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_card_save_v1"));
  core->card_delete_ = reinterpret_cast<decltype(core->card_delete_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_card_delete_v1"));
    core->http_auth_begin_ = reinterpret_cast<decltype(core->http_auth_begin_)>(
        base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_http_auth_begin_v1"));
    core->login_open_with_http_auth_ = reinterpret_cast<decltype(core->login_open_with_http_auth_)>(
        base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_open_v4"));
    core->http_auth_submit_ = reinterpret_cast<decltype(core->http_auth_submit_)>(
        base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_http_auth_submit_v1"));
    core->http_auth_finish_ = reinterpret_cast<decltype(core->http_auth_finish_)>(
        base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_http_auth_finish_v1"));
  core->login_open_with_addresses_ = reinterpret_cast<decltype(core->login_open_with_addresses_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_open_v2"));
  core->login_choose_with_addresses_ = reinterpret_cast<decltype(core->login_choose_with_addresses_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_choose_v5"));
  core->address_list_ = reinterpret_cast<decltype(core->address_list_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_addresses_list_v1"));
  core->address_save_ = reinterpret_cast<decltype(core->address_save_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_address_save_v1"));
  core->address_delete_ = reinterpret_cast<decltype(core->address_delete_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_address_delete_v1"));
  core->login_report_ = reinterpret_cast<decltype(core->login_report_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_report_v2"));
  core->login_choose_ = reinterpret_cast<decltype(core->login_choose_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_choose_v4"));
  core->login_choose_with_revision_ = reinterpret_cast<decltype(core->login_choose_with_revision_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_choose_v3"));
  if (core->login_open_ && !core->login_choose_) {
    if (core->login_choose_with_revision_) {
      LOG(WARNING) << "The native core lacks ohm_host_login_choose_v4; using v3 password fills.";
    } else {
      LOG(ERROR) << "The native core lacks compatible login choice exports; the login vault is unavailable.";
    }
  }
  core->login_confirm_fill_ = reinterpret_cast<decltype(core->login_confirm_fill_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_confirm_fill_v1"));
  core->login_lifecycle_ = reinterpret_cast<decltype(core->login_lifecycle_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_login_lifecycle_v1"));
  core->enable_filter_downloads_ = reinterpret_cast<decltype(core->enable_filter_downloads_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_enable_filter_downloads_v1"));
  core->due_filter_downloads_ = reinterpret_cast<decltype(core->due_filter_downloads_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_due_filter_downloads_v1"));
  core->finish_filter_download_ = reinterpret_cast<decltype(core->finish_filter_download_)>(
      base::GetFunctionPointerFromNativeLibrary(library, "ohm_host_finish_filter_download_v1"));
  if (core->abi_version_() != OHM_ABI_VERSION) {
    LOG(ERROR) << "The native core speaks ABI " << core->abi_version_() << ", not " << OHM_ABI_VERSION;
    return nullptr;
  }
  return core;
}

// The library stays loaded until the process exits: ohm_core.h forbids
// unloading a Native AOT library.
CoreLibrary::~CoreLibrary() = default;

std::vector<uint8_t> CoreLibrary::Take(ohm_buffer_t& buffer) {
  std::vector<uint8_t> bytes;
  if (buffer.bytes && buffer.length) bytes.assign(buffer.bytes, buffer.bytes + buffer.length);
  if (buffer.bytes) buffer_free_(&buffer);
  return bytes;
}

CoreReply CoreLibrary::Create(const std::vector<uint8_t>& fingerprint, const std::vector<uint8_t>& configuration,
                              uint64_t* app) {
  ohm_buffer_t rejection{};
  CoreReply reply;
  reply.status = create_(fingerprint.data(), fingerprint.size(), configuration.data(), configuration.size(), app,
                         &rejection);
  reply.bytes = Take(rejection);
  return reply;
}

CoreReply CoreLibrary::Dispatch(uint64_t app, const std::vector<uint8_t>& intent) {
  ohm_buffer_t output{};
  CoreReply reply;
  reply.status = dispatch_(app, intent.data(), intent.size(), &output);
  reply.bytes = Take(output);
  return reply;
}

CoreReply CoreLibrary::FrameRemoved(uint64_t app, const std::string& window) {
  if (!frame_removed_) return {OHM_INTERNAL_ERROR, {}};
  ohm_buffer_t output{};
  CoreReply reply;
  reply.status = frame_removed_(app, window.c_str(), &output);
  reply.bytes = Take(output);
  return reply;
}

CoreReply CoreLibrary::HandoffPage(uint64_t app, const std::string& page, const std::string& source,
                                   const std::string& destination, bool commit) {
  if (!handoff_page_) return {OHM_INTERNAL_ERROR, {}};
  ohm_buffer_t output{};
  const auto status = handoff_page_(app, page.c_str(), source.c_str(), destination.c_str(), commit, &output);
  return {status, Take(output)};
}

CoreReply CoreLibrary::Query(uint64_t app, const std::vector<uint8_t>& query) {
  ohm_buffer_t output{};
  CoreReply reply;
  reply.status = query_(app, query.data(), query.size(), &output);
  reply.bytes = Take(output);
  return reply;
}

bool CoreLibrary::EnableFilterDownloads(uint64_t app, bool protects_scriptlets) {
  return enable_filter_downloads_ && due_filter_downloads_ && finish_filter_download_ &&
         enable_filter_downloads_(app, protects_scriptlets) == OHM_OK;
}

CoreReply CoreLibrary::DueFilterDownloads(uint64_t app) {
  ohm_buffer_t output{};
  const ohm_status_t status = due_filter_downloads_(app, &output);
  return {status, Take(output)};
}

CoreReply CoreLibrary::FinishFilterDownload(uint64_t app, const engine::Bytes& result) {
  ohm_buffer_t output{};
  const ohm_status_t status = finish_filter_download_(app, result.data(), result.size(), &output);
  return {status, Take(output)};
}

std::string CoreLibrary::BridgeSource(std::string_view name) {
  if (!bridge_source_) {
    return {};
  }
  ohm_buffer_t source{};
  const ohm_status_t status = bridge_source_(
      reinterpret_cast<const uint8_t*>(name.data()), name.size(), &source);
  auto bytes = Take(source);
  return status == OHM_OK ? std::string(bytes.begin(), bytes.end())
                            : std::string();
}

uint64_t CoreLibrary::OpenLogin(uint64_t app,
                                const engine::Guid& window,
                                const base::FilePath& profile) {
  if (!login_open_ || !login_report_ || (!login_choose_ && !login_choose_with_revision_) ||
      !login_confirm_fill_ || !login_lifecycle_) {
    return 0;
  }
  const std::string path = profile.AsUTF8Unsafe();
  uint64_t login = 0;
  const auto open = HasHttpAuthentication() ? login_open_with_http_auth_
                                : HasCards() ? login_open_with_cards_
                              : HasAddresses() ? login_open_with_addresses_ : login_open_;
  return open(app, window.data(),
                     reinterpret_cast<const uint8_t*>(path.data()), path.size(),
                     &login) == OHM_OK
             ? login
             : 0;
}

CoreReply CoreLibrary::ReportLogin(uint64_t login,
                                   const engine::Bytes& context,
                                   std::string_view body) {
  ohm_buffer_t output{};
  const ohm_status_t status = login_report_(
      login, context.data(), context.size(),
      reinterpret_cast<const uint8_t*>(body.data()), body.size(), &output);
  return {status, Take(output)};
}

ohm_status_t CoreLibrary::ChooseLogin(uint64_t login,
                                       const engine::Bytes& context,
                                       const engine::Guid& choice,
                                       void* sink_context,
                                       LoginFillSink sink,
                                       AddressFillSink address_sink,
                                       bool card_verified) {
  if (HasCards()) {
    return login_choose_with_cards_(login, context.data(), context.size(), choice.data(),
                                    sink_context, sink, address_sink, card_verified ? 1 : 0);
  }
  if (HasAddresses()) {
    return login_choose_with_addresses_(login, context.data(), context.size(),
                                        choice.data(), sink_context, sink, address_sink);
  }
  if (login_choose_) {
    return login_choose_(login, context.data(), context.size(), choice.data(), sink_context, sink);
  }
  if (!login_choose_with_revision_ || !sink) return OHM_INVALID_STATE;
  struct Delivery {
    void* target;
    LoginFillSink receive;
  } delivery{sink_context, sink};
  return login_choose_with_revision_(
      login, context.data(), context.size(), choice.data(), &delivery,
      [](void* data, const uint8_t* form, size_t form_size, int32_t reading,
         int32_t user_index, const uint8_t* user, size_t user_size,
         int32_t secret_index, const uint8_t* secret, size_t secret_size,
         const int32_t* fields, size_t field_count, const uint8_t* id,
         const uint8_t* owner, int64_t revision) -> ohm_status_t {
        auto& sink = *static_cast<Delivery*>(data);
        return sink.receive(sink.target, form, form_size, reading, user_index, user, user_size,
                            secret_index, secret, secret_size, fields, field_count, id, owner,
                            revision, /*fills_code=*/0);
      });
}

bool CoreLibrary::HasHttpAuthentication() const {
  return HasCards() && login_open_with_http_auth_ && http_auth_begin_ &&
      http_auth_submit_ && http_auth_finish_;
}

std::optional<std::string> CoreLibrary::BeginHttpAuthentication(
    uint64_t login, const engine::Bytes& challenge, void* target, HttpAuthSink receive) {
  ohm_buffer_t saving_space{};
  const auto status = http_auth_begin_(login, challenge.data(), challenge.size(), &saving_space, target, receive);
  auto name = Take(saving_space);
  if (status != OHM_OK || name.empty()) return std::nullopt;
  return std::string(name.begin(), name.end());
}

void CoreLibrary::SubmitHttpAuthentication(uint64_t login, const engine::Guid& page,
                                           std::string_view username, std::string_view password) {
  http_auth_submit_(login, page.data(), reinterpret_cast<const uint8_t*>(username.data()),
                    username.size(), reinterpret_cast<const uint8_t*>(password.data()), password.size());
}

void CoreLibrary::FinishHttpAuthentication(uint64_t login, const engine::Guid& page, bool succeeded) {
  http_auth_finish_(login, page.data(), succeeded ? 1 : 0);
}

bool CoreLibrary::HasCards() const {
  return HasAddresses() && login_open_with_cards_ && login_choose_with_cards_ &&
         card_list_ && card_read_ && card_details_ && card_save_ && card_delete_;
}

ohm_status_t CoreLibrary::ListCards(uint64_t login, std::string_view search,
                                      void* target, GeneratedPasswordSink receive) {
  return card_list_(login, reinterpret_cast<const uint8_t*>(search.data()), search.size(), target, receive);
}

ohm_status_t CoreLibrary::ReadCard(uint64_t login, const engine::Guid& id, int64_t revision,
                                     void* target, GeneratedPasswordSink receive) {
  return card_read_(login, id.data(), revision, target, receive);
}

ohm_status_t CoreLibrary::CardDetails(uint64_t login, std::string_view number,
                                        void* target, GeneratedPasswordSink receive) {
  return card_details_(login, reinterpret_cast<const uint8_t*>(number.data()), number.size(), target, receive);
}

ohm_status_t CoreLibrary::SaveCard(uint64_t login, int64_t revision, std::string_view record) {
  return card_save_(login, revision, reinterpret_cast<const uint8_t*>(record.data()), record.size());
}

ohm_status_t CoreLibrary::DeleteCard(uint64_t login, const engine::Guid& id, int64_t revision) {
  return card_delete_(login, id.data(), revision);
}

bool CoreLibrary::HasAddresses() const {
  return login_open_with_addresses_ && login_choose_with_addresses_ &&
         address_list_ && address_save_ && address_delete_;
}

ohm_status_t CoreLibrary::ListAddresses(uint64_t login, std::string_view search,
                                         void* target, GeneratedPasswordSink receive) {
  return address_list_(login, reinterpret_cast<const uint8_t*>(search.data()), search.size(), target, receive);
}

ohm_status_t CoreLibrary::SaveAddress(uint64_t login, int64_t revision, std::string_view record) {
  return address_save_(login, revision, reinterpret_cast<const uint8_t*>(record.data()), record.size());
}

ohm_status_t CoreLibrary::DeleteAddress(uint64_t login, const engine::Guid& id, int64_t revision) {
  return address_delete_(login, id.data(), revision);
}

void CoreLibrary::ConfirmLoginFill(uint64_t login,
                                   const engine::Bytes& context,
                                   const LoginFillRevision& version) {
  login_confirm_fill_(login, context.data(), context.size(), version.id.data(),
                      version.owner.data(), version.revision);
}

bool CoreLibrary::HasLoginManagement() const {
  return login_list_ && login_read_ && login_save_ && login_remove_ && login_move_;
}

std::optional<std::string> CoreLibrary::LoginUnlockName(uint64_t login,
                                                       const engine::Guid& space,
                                                       const engine::Guid& request) {
  if (!login_unlock_name_) return std::nullopt;
  ohm_buffer_t reply{};
  auto status = login_unlock_name_(login, space.data(), request.data(), &reply);
  auto name = Take(reply);
  if (status != OHM_OK) return std::nullopt;
  return std::string(name.begin(), name.end());
}

bool CoreLibrary::AttestLoginUnlock(uint64_t login, const engine::Guid& space,
                                    const engine::Guid& request) {
  return login_unlock_attest_ && login_unlock_attest_(login, space.data(), request.data()) == OHM_OK;
}

CoreReply CoreLibrary::ListLogins(uint64_t login, const engine::Guid& space,
                                 std::string_view filter) {
  ohm_buffer_t reply{};
  auto status = login_list_(login, space.data(),
                           reinterpret_cast<const uint8_t*>(filter.data()),
                           filter.size(), &reply);
  return {status, Take(reply)};
}

ohm_status_t CoreLibrary::GeneratePassword(uint64_t login, void* target, GeneratedPasswordSink sink) {
  return login_generate_ ? login_generate_(login, target, sink) : OHM_INVALID_STATE;
}

ohm_status_t CoreLibrary::ReadLogin(uint64_t login, std::string_view selection,
                                     void* target, LoginRecordSink sink) {
  const auto* request = reinterpret_cast<const uint8_t*>(selection.data());
  if (login_read_with_capabilities_)
    return login_read_with_capabilities_(login, request, selection.size(), target, sink);
  if (!login_read_ || !sink) return OHM_INVALID_STATE;
  struct Delivery {
    void* target;
    LoginRecordSink receive;
  } delivery{target, sink};
  return login_read_(
      login, request, selection.size(), &delivery,
      [](void* data, const uint8_t* site, size_t site_size, const uint8_t* user, size_t user_size,
         const uint8_t* password, size_t password_size, const uint8_t* notes, size_t notes_size,
         const uint8_t* sites, size_t sites_size) -> ohm_status_t {
        auto& sink = *static_cast<Delivery*>(data);
        return sink.receive(sink.target, site, site_size, user, user_size, password, password_size,
                            notes, notes_size, sites, sites_size, /*supports_codes=*/0);
      });
}

bool CoreLibrary::HasLoginCodes() const {
  return login_read_code_ && login_save_code_;
}

ohm_status_t CoreLibrary::ReadLoginCode(uint64_t login, std::string_view selection,
                                         std::optional<std::string_view> preview,
                                         void* target, LoginCodeSink sink) {
  if (!HasLoginCodes()) return OHM_INVALID_STATE;
  return login_read_code_(login, reinterpret_cast<const uint8_t*>(selection.data()), selection.size(),
                          preview ? reinterpret_cast<const uint8_t*>(preview->data()) : nullptr,
                          preview ? preview->size() : 0, target, sink);
}

ohm_status_t CoreLibrary::SaveLogin(uint64_t login, std::string_view selection,
                                     std::string_view site, std::string_view username,
                                     std::string_view password, std::string_view notes,
                                     std::string_view additional_sites,
                                     std::optional<std::string_view> code) {
  if (code) {
    if (!HasLoginCodes()) return OHM_INVALID_STATE;
    return login_save_code_(login, reinterpret_cast<const uint8_t*>(selection.data()),
                            selection.size(), reinterpret_cast<const uint8_t*>(site.data()),
                            site.size(), reinterpret_cast<const uint8_t*>(username.data()),
                            username.size(), reinterpret_cast<const uint8_t*>(password.data()),
                            password.size(), reinterpret_cast<const uint8_t*>(notes.data()), notes.size(),
                            reinterpret_cast<const uint8_t*>(additional_sites.data()), additional_sites.size(),
                            reinterpret_cast<const uint8_t*>(code->data()), code->size());
  }
  return login_save_(login, reinterpret_cast<const uint8_t*>(selection.data()),
                     selection.size(), reinterpret_cast<const uint8_t*>(site.data()),
                     site.size(), reinterpret_cast<const uint8_t*>(username.data()),
                     username.size(), reinterpret_cast<const uint8_t*>(password.data()),
                     password.size(), reinterpret_cast<const uint8_t*>(notes.data()), notes.size(),
                     reinterpret_cast<const uint8_t*>(additional_sites.data()), additional_sites.size());
}

ohm_status_t CoreLibrary::RemoveLogins(uint64_t login, std::string_view selection) {
  return login_remove_(login, reinterpret_cast<const uint8_t*>(selection.data()),
                       selection.size());
}

ohm_status_t CoreLibrary::MoveLogins(uint64_t login, std::string_view selection) {
  return login_move_(login, reinterpret_cast<const uint8_t*>(selection.data()),
                     selection.size());
}

void CoreLibrary::UpdateLogin(uint64_t login, LoginLifecycle change) {
  login_lifecycle_(login, static_cast<int32_t>(change));
}

bool CoreLibrary::HasLoginFiles() const {
  return login_file_space_ && login_export_ && login_import_preview_ &&
         login_import_commit_ && login_import_cancel_;
}

CoreReply CoreLibrary::LoginFileSpace(uint64_t login, const engine::Guid& space, bool importing) {
  ohm_buffer_t buffer{};
  const auto status = login_file_space_(login, space.data(), importing, &buffer);
  return {status, Take(buffer)};
}

ohm_status_t CoreLibrary::ExportLogins(uint64_t login, const engine::Guid& space,
                                         const engine::Guid& profile,
                                         std::string_view selection, void* target, GeneratedPasswordSink sink) {
  return login_export_(login, space.data(), profile.data(), reinterpret_cast<const uint8_t*>(selection.data()),
                       selection.size(), target, sink);
}

CoreReply CoreLibrary::PreviewLoginImport(uint64_t login, const engine::Guid& space,
                                          const engine::Guid& profile, std::string_view contents) {
  ohm_buffer_t buffer{};
  const auto status = login_import_preview_(login, space.data(), profile.data(),
      reinterpret_cast<const uint8_t*>(contents.data()), contents.size(), &buffer);
  return {status, Take(buffer)};
}

ohm_status_t CoreLibrary::CompareLoginImport(uint64_t login, const engine::Guid& review,
                                               int account_row, void* target, ImportPasswordSink sink) {
  return login_import_compare_ ? login_import_compare_(login, review.data(), account_row, target, sink)
                               : OHM_INVALID_STATE;
}

CoreReply CoreLibrary::CommitLoginImport(uint64_t login, const engine::Guid& review, std::string_view rows) {
  ohm_buffer_t buffer{};
  const auto status = login_import_commit_(login, review.data(), reinterpret_cast<const uint8_t*>(rows.data()),
                                           rows.size(), &buffer);
  return {status, Take(buffer)};
}

void CoreLibrary::CancelLoginImport(uint64_t login) {
  login_import_cancel_(login);
}

CoreReply CoreLibrary::Drain(uint64_t app) {
  ohm_buffer_t output{};
  CoreReply reply;
  reply.status = drain_(app, &output);
  reply.bytes = Take(output);
  return reply;
}

ohm_status_t CoreLibrary::EndTurn(uint64_t app) {
  return end_turn_(app);
}

ohm_status_t CoreLibrary::SetWake(uint64_t app, ohm_wake_t wake, void* context) {
  return set_wake_(app, wake, context);
}

CoreReply CoreLibrary::RegisterEngine(uint64_t app, const std::vector<uint8_t>& fingerprint,
                                      const std::vector<uint8_t>& registration,
                                      const ohm_engine_binding_t& binding, uint64_t* engine) {
  ohm_buffer_t rejection{};
  CoreReply reply;
  reply.status = engine_register_(app, fingerprint.data(), fingerprint.size(), registration.data(),
                                  registration.size(), &binding, engine, &rejection);
  reply.bytes = Take(rejection);
  return reply;
}

CoreReply CoreLibrary::Restore(const std::vector<uint8_t>& fingerprint, const std::vector<uint8_t>& configuration) {
  if (!restore_) return {OHM_INTERNAL_ERROR, {}};
  ohm_buffer_t rejection{};
  CoreReply reply;
  reply.status = restore_(fingerprint.data(), fingerprint.size(), configuration.data(), configuration.size(), &rejection);
  reply.bytes = Take(rejection);
  return reply;
}

ohm_status_t CoreLibrary::Destroy(uint64_t app) {
  return destroy_ ? destroy_(app) : OHM_INTERNAL_ERROR;
}

}  // namespace ohm
