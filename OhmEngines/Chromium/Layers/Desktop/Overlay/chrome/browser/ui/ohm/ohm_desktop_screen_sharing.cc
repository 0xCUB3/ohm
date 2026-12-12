#include "chrome/browser/ui/ohm/ohm_desktop_screen_sharing.h"

#include <algorithm>
#include <set>
#include <utility>
#include <vector>

#include "base/functional/bind.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/strings/utf_string_conversions.h"
#include "base/task/sequenced_task_runner.h"
#include "base/types/expected.h"
#include "chrome/browser/media/webrtc/capture_policy_utils.h"
#include "chrome/browser/media/webrtc/desktop_media_picker.h"
#include "chrome/browser/media/webrtc/media_capture_devices_dispatcher.h"
#include "chrome/browser/media/webrtc/media_stream_capture_indicator.h"
#include "chrome/browser/picture_in_picture/picture_in_picture_window_manager.h"
#include "chrome/browser/ui/ohm/ohm_desktop_host.h"
#include "chrome/browser/ui/ohm/ohm_engine_binding.h"
#include "chrome/browser/ui/ohm/ohm_engine_page.h"
#include "chrome/browser/ui/ohm/ohm_engine_prompts.h"
#include "chrome/browser/ui/ohm/ohm_engine_screen_sharing.h"
#include "components/url_formatter/elide_url.h"
#include "content/public/browser/media_stream_request.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/render_process_host.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_media_capture_id.h"
#include "third_party/blink/public/mojom/mediastream/media_stream.mojom.h"
#include "url/origin.h"

namespace ohm {
namespace {

using blink::mojom::MediaStreamRequestResult;
using blink::mojom::MediaStreamType;
using content::DesktopMediaID;

EnginePage* ShownPage(content::WebContents* contents) {
  if (!contents) {
    return nullptr;
  }
  if (EnginePage* page = EngineBinding::Get().PageFor(contents)) {
    return page;
  }
  auto* picture = PictureInPictureWindowManager::GetInstance();
  return contents == picture->GetChildWebContents()
             ? EngineBinding::Get().PageFor(picture->GetWebContents())
             : nullptr;
}

class DesktopScreenSharingPicker : public DesktopMediaPicker,
                                  public content::WebContentsObserver {
 public:
  DesktopScreenSharingPicker(const content::MediaStreamRequest& request,
                             const EnginePage& page)
      : page_id_(page.id()),
        origin_(request.security_origin),
        requester_(request.render_process_id, request.render_frame_id),
        own_tab_only_(request.video_type ==
                      MediaStreamType::DISPLAY_VIDEO_CAPTURE_THIS_TAB),
        excludes_own_tab_(request.exclude_self_browser_surface) {
    Requests().insert(this);
  }

  ~DesktopScreenSharingPicker() override {
    Requests().erase(this);
    Withdraw();
  }

  static DesktopScreenSharingPicker* Find(const engine::Guid& offer) {
    const auto found = std::ranges::find_if(
        Requests(), [&offer](const auto* picker) {
          return picker->offer_ == offer;
        });
    return found == Requests().end() ? nullptr : *found;
  }

  static bool CancelRequests(const engine::Guid& page_id) {
    bool canceled = false;
    for (auto* picker : Requests()) {
      if (picker->page_id_ == page_id && !picker->canceled_) {
        picker->Withdraw();
        picker->Cancel();
        canceled = true;
      }
    }
    return canceled;
  }

  void Show(const Params& params,
            std::vector<std::unique_ptr<DesktopMediaList>> source_lists,
            DoneCallback done_callback) override {
    done_ = std::move(done_callback);
    if (canceled_) {
      Finish(base::unexpected(MediaStreamRequestResult::INVALID_STATE));
      return;
    }
    params_ = params;
    for (auto& list : source_lists) {
      const auto type = list->GetMediaListType();
      if (type == DesktopMediaList::Type::kWindow ||
          type == DesktopMediaList::Type::kScreen) {
        window_sources_.push_back(std::move(list));
      }
    }
    auto* requester = content::RenderFrameHost::FromID(requester_);
    if (!requester || !requester->IsActive()) {
      Finish(base::unexpected(MediaStreamRequestResult::INVALID_STATE));
      return;
    }
    auto* contents = content::WebContents::FromRenderFrameHost(requester);
    EnginePage* page = ShownPage(contents);
    if (!page || page->id() != page_id_) {
      Finish(base::unexpected(MediaStreamRequestResult::INVALID_STATE));
      return;
    }
    Observe(contents);
    question_ = EngineBinding::Get().Prompts().AskToShareScreen(
        page_id_, origin_, page->web_contents()->GetLastCommittedURL(),
        base::BindOnce(&DesktopScreenSharingPicker::PermissionAnswered,
                       weak_factory_.GetWeakPtr()));
  }

  bool Choose(const engine::ChooseShareSource& choice) {
    if (choice.page_id != page_id_) {
      return false;
    }
    WithdrawOffer();
    switch (choice.choice) {
      case engine::ShareSourceChoice::kCancel:
        Finish(base::unexpected(
            MediaStreamRequestResult::PERMISSION_DENIED_BY_USER));
        return true;
      case engine::ShareSourceChoice::kWindowOrScreen:
        base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
            FROM_HERE, base::BindOnce(&DesktopScreenSharingPicker::ShowWindows,
                                     weak_factory_.GetWeakPtr()));
        return true;
      case engine::ShareSourceChoice::kTab:
        return ChooseTab(choice);
    }
  }

 private:
  static std::set<DesktopScreenSharingPicker*>& Requests() {
    static base::NoDestructor<std::set<DesktopScreenSharingPicker*>> requests;
    return *requests;
  }

  void RenderFrameHostStateChanged(
      content::RenderFrameHost* frame,
      content::RenderFrameHost::LifecycleState old_state,
      content::RenderFrameHost::LifecycleState new_state) override {
    if (frame->GetGlobalId() == requester_ &&
        old_state == content::RenderFrameHost::LifecycleState::kActive &&
        new_state != content::RenderFrameHost::LifecycleState::kActive) {
      Withdraw();
      Cancel();
    }
  }

  void WebContentsDestroyed() override {
    Withdraw();
    Cancel();
  }

  void Cancel() {
    canceled_ = true;
    weak_factory_.InvalidateWeakPtrs();
    platform_picker_.reset();
    Finish(base::unexpected(MediaStreamRequestResult::INVALID_STATE));
  }

  void PermissionAnswered(bool allowed) {
    question_.reset();
    if (!allowed) {
      Finish(base::unexpected(MediaStreamRequestResult::PERMISSION_DENIED));
      return;
    }
    const auto tabs = ShareableTabs();
    if (tabs.empty()) {
      ShowWindows();
      return;
    }
    engine::ShareSourcesOffered offer{
        .page_id = page_id_,
        .share_id = RandomGuid(),
        .site = base::UTF16ToUTF8(url_formatter::FormatOriginForSecurityDisplay(
            url::Origin::Create(origin_),
            url_formatter::SchemeDisplay::OMIT_HTTP_AND_HTTPS)),
        .audio = params_.request_audio};
    for (const EnginePage* tab : tabs) {
      auto* contents = tab->web_contents();
      const GURL& url = contents->GetLastCommittedURL();
      offer.tabs.push_back({
          .page_id = tab->id(),
          .title = base::UTF16ToUTF8(contents->GetTitle()),
          .url = url.is_valid() ? std::make_optional(PresentedURL(url))
                                : std::nullopt,
          .icon = tab->icon(),
      });
    }
    if (!DesktopHost::Get().PresentForPage(page_id_, offer)) {
      Finish(base::unexpected(
          MediaStreamRequestResult::PERMISSION_DENIED_BY_USER));
      return;
    }
    offer_ = offer.share_id;
    for (const auto& tab : offer.tabs) {
      offered_tabs_.push_back(tab.page_id);
    }
  }

  std::vector<EnginePage*> ShareableTabs() const {
    EnginePage* own = ShownPage(web_contents());
    if (!own) {
      return {};
    }
    const auto level =
        capture_policy::GetAllowedCaptureLevel(origin_, web_contents());
    const auto allowed =
        capture_policy::GetIncludableWebContentsFilter(origin_, level);
    std::vector<EnginePage*> tabs;
    for (EnginePage* page : EngineBinding::Get().LivePages()) {
      auto* contents = page->web_contents();
      if (page->phase() == EnginePage::Phase::kLive &&
          page->window() == own->window() &&
          contents->GetBrowserContext() ==
              own->web_contents()->GetBrowserContext() &&
          (own_tab_only_ ? page == own : page != own || !excludes_own_tab_) &&
          !contents->IsCrashed() &&
          contents->GetPrimaryMainFrame()->IsRenderFrameLive() &&
          allowed.Run(contents)) {
        tabs.push_back(page);
      }
    }
    return tabs;
  }

  bool ChooseTab(const engine::ChooseShareSource& choice) {
    if (choice.tab_page_id &&
        std::ranges::contains(offered_tabs_, *choice.tab_page_id)) {
      for (EnginePage* tab : ShareableTabs()) {
        if (tab->id() != *choice.tab_page_id) {
          continue;
        }
        auto* main = tab->web_contents()->GetPrimaryMainFrame();
        DesktopMediaID source(
            DesktopMediaID::TYPE_WEB_CONTENTS, DesktopMediaID::kNullId,
            content::WebContentsMediaCaptureId(
                main->GetProcess()->GetDeprecatedID(), main->GetRoutingID()));
        source.audio_share = params_.request_audio && choice.audio;
        Finish(source);
        return true;
      }
    }
    Finish(base::unexpected(MediaStreamRequestResult::INVALID_STATE));
    return false;
  }

  void ShowWindows() {
    if (own_tab_only_ || window_sources_.empty() || !web_contents()) {
      Finish(base::unexpected(
          MediaStreamRequestResult::CAPTURE_NOT_ALLOWED_BY_POLICY));
      return;
    }
    // Tabs are offered in Ohm. The window and display picker offers no
    // audio, as on the Mac.
    params_.request_audio = false;
    platform_picker_ = DesktopMediaPicker::Create(nullptr);
    platform_picker_->Show(
        params_, std::move(window_sources_),
        base::BindOnce(&DesktopScreenSharingPicker::Finish,
                       weak_factory_.GetWeakPtr()));
  }

  void Withdraw() {
    if (question_ && !EngineBinding::Get().disposing()) {
      EngineBinding::Get().Prompts().WithdrawShare(*question_);
    }
    question_.reset();
    WithdrawOffer();
  }

  void WithdrawOffer() {
    if (!offer_) {
      return;
    }
    if (!EngineBinding::Get().disposing()) {
      DesktopHost::Get().PresentForPage(
          page_id_, engine::ShareSourcesWithdrawn{
                        .page_id = page_id_, .share_id = *offer_});
    }
    offer_.reset();
  }

  void Finish(DoneCallbackArgumentType result) {
    // The media handler can destroy this picker while receiving the answer.
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE,
        base::BindOnce(&DesktopScreenSharingPicker::Complete,
                       weak_factory_.GetWeakPtr(), std::move(result)));
  }

  void Complete(DoneCallbackArgumentType result) {
    if (done_) {
      std::move(done_).Run(std::move(result));
    }
  }

  const engine::Guid page_id_;
  const GURL origin_;
  const content::GlobalRenderFrameHostId requester_;
  const bool own_tab_only_;
  const bool excludes_own_tab_;
  Params params_;
  DoneCallback done_;
  std::optional<engine::Guid> question_;
  std::optional<engine::Guid> offer_;
  std::vector<engine::Guid> offered_tabs_;
  std::vector<std::unique_ptr<DesktopMediaList>> window_sources_;
  std::unique_ptr<DesktopMediaPicker> platform_picker_;
  bool canceled_ = false;
  base::WeakPtrFactory<DesktopScreenSharingPicker> weak_factory_{this};
};

}  // namespace

std::unique_ptr<DesktopMediaPicker> CreateDesktopScreenSharingPicker(
    content::WebContents* contents,
    const content::MediaStreamRequest& request) {
  if (request.video_type != MediaStreamType::DISPLAY_VIDEO_CAPTURE &&
      request.video_type != MediaStreamType::DISPLAY_VIDEO_CAPTURE_THIS_TAB) {
    return nullptr;
  }
  EnginePage* page = ShownPage(contents);
  return page ? std::make_unique<DesktopScreenSharingPicker>(request, *page)
              : nullptr;
}

std::optional<bool> AnswerDesktopShareChoice(
    const engine::ChooseShareSource& choice) {
  auto* picker = DesktopScreenSharingPicker::Find(choice.share_id);
  return picker ? std::make_optional(picker->Choose(choice)) : std::nullopt;
}

std::optional<bool> StopDesktopScreenSharing(
    const engine::StopMediaCapture& request) {
  if (request.permission != engine::SitePermission::kScreenSharing) {
    return std::nullopt;
  }
  const bool canceled =
      DesktopScreenSharingPicker::CancelRequests(request.page_id);
  EnginePage* page = EngineBinding::Get().Find(GuidText(request.page_id));
  auto* contents = page ? page->web_contents() : nullptr;
  if (!contents) {
    return canceled;
  }
  const auto indicator = MediaCaptureDevicesDispatcher::GetInstance()
                             ->GetMediaStreamCaptureIndicator();
  const bool capturing = indicator->IsCapturingTab(contents) ||
                         indicator->IsCapturingWindow(contents) ||
                         indicator->IsCapturingDisplay(contents);
  if (capturing) {
    indicator->StopMediaCapturing(contents,
                                 MediaStreamCaptureIndicator::kDisplayMedia);
  }
  const bool stopped_tab_sharing = StopTabSharing(contents);
  return canceled || capturing || stopped_tab_sharing;
}

}  // namespace ohm
