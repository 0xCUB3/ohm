#include "chrome/browser/ui/ohm/ohm_request_filter.h"

#include "build/build_config.h"

#if BUILDFLAG(IS_WIN)
#include <windows.h>
#else
#include <dlfcn.h>
#endif

#include <algorithm>
#include <atomic>
#include <map>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "base/base64.h"
#include "base/byte_size.h"
#include "base/functional/bind.h"
#include "base/no_destructor.h"
#include "base/task/sequenced_task_runner.h"
#include "base/task/thread_pool.h"
#include "base/time/time.h"
#include "chrome/browser/ui/ohm/ohm_chrome_hooks.h"
#include "chrome/browser/ui/ohm/ohm_content_filter.h"
#include "chrome/browser/ui/ohm/ohm_core.h"
#include "chrome/browser/ui/ohm/ohm_engine_binding.h"
#include "chrome/browser/ui/ohm/ohm_engine_page.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/browser_task_traits.h"
#include "content/public/browser/browser_thread.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/visibility.h"
#include "content/public/browser/web_contents.h"
#include "extensions/browser/api/web_request/web_request_api.h"
#include "extensions/browser/browser_context_keyed_api_factory.h"
#include "mojo/public/cpp/bindings/pending_receiver.h"
#include "mojo/public/cpp/bindings/pending_remote.h"
#include "mojo/public/cpp/bindings/receiver_set.h"
#include "mojo/public/cpp/bindings/remote.h"
#include "mojo/public/cpp/bindings/receiver.h"
#include "mojo/public/cpp/system/data_pipe.h"
#include "net/base/isolation_info.h"
#include "net/base/net_errors.h"
#include "net/base/schemeful_site.h"
#include "net/http/http_request_headers.h"
#include "net/http/http_response_headers.h"
#include "net/url_request/redirect_info.h"
#include "services/network/public/cpp/http_request_headers_update_params.h"
#include "services/network/public/cpp/resource_request.h"
#include "services/network/public/cpp/url_loader_completion_status.h"
#include "services/network/public/cpp/url_loader_factory_builder.h"
#include "services/network/public/mojom/early_hints.mojom.h"
#include "services/network/public/mojom/fetch_api.mojom.h"
#include "services/network/public/mojom/url_loader.mojom.h"
#include "services/network/public/mojom/url_loader_factory.mojom.h"
#include "services/network/public/mojom/url_response_head.mojom.h"
#include "services/network/public/mojom/websocket.mojom.h"
#include "third_party/blink/public/mojom/loader/resource_load_info.mojom-shared.h"
#include "url/origin.h"
#include "url/scheme_host_port.h"

namespace ohm {

namespace {

// How long what the filter stopped waits to be reported together.
constexpr base::TimeDelta kReportInterval = base::Milliseconds(250);

using SlotCheck = int32_t (*)(const ohm_content_filter_slot_t* slot,
                              const ohm_content_filter_request_t* request,
                              ohm_content_filter_decision_t* decision,
                              ohm_content_filter_buffer_t* redirect);
using BufferFree = void (*)(ohm_content_filter_buffer_t* buffer);
using SlotAddress = ohm_status_t(OHM_CALL*)(uint64_t app, void** slot);

// The core's content filter, found once: the slot the core keeps the filter in
// force in, and the check and buffer release its library exports.
struct ContentFilter {
  std::atomic<const ohm_content_filter_slot_t*> slot{nullptr};
  std::atomic<SlotCheck> check{nullptr};
  std::atomic<BufferFree> free{nullptr};
};

// What the filter decided for a request, and for a redirect, the resource to
// serve in its place.
struct Verdict {
  uint8_t verdict = OHM_CONTENT_FILTER_ALLOW;
  std::string redirect;
};

// Answers `client` with `body` as a resource of `mime`, as a server would, in
// place of a request the filter redirected.
void Serve(network::mojom::URLLoaderClient& client, const std::string& mime, const std::string& body) {
  mojo::ScopedDataPipeProducerHandle producer;
  mojo::ScopedDataPipeConsumerHandle consumer;
  if (mojo::CreateDataPipe(std::max<size_t>(body.size(), 1), producer, consumer) != MOJO_RESULT_OK) {
    client.OnComplete(network::URLLoaderCompletionStatus(net::ERR_BLOCKED_BY_CLIENT));
    return;
  }
  size_t written = 0;
  if (!body.empty() &&
      producer->WriteData(base::as_byte_span(body), MOJO_WRITE_DATA_FLAG_ALL_OR_NONE, written) != MOJO_RESULT_OK) {
    client.OnComplete(network::URLLoaderCompletionStatus(net::ERR_BLOCKED_BY_CLIENT));
    return;
  }
  producer.reset();
  auto head = network::mojom::URLResponseHead::New();
  head->headers = base::MakeRefCounted<net::HttpResponseHeaders>("HTTP/1.1 200 OK");
  head->headers->SetHeader("Content-Type", mime);
  head->headers->SetHeader("Access-Control-Allow-Origin", "*");
  head->mime_type = mime;
  head->content_length = static_cast<int64_t>(body.size());
  client.OnReceiveResponse(std::move(head), std::move(consumer), std::nullopt);
  network::URLLoaderCompletionStatus status(net::OK);
  status.decoded_body_length = base::ByteSize(body.size());
  client.OnComplete(status);
}

// The type and bytes of a `data:<type>;base64,<bytes>` URL, or nothing for a
// URL in another form.
std::optional<std::pair<std::string, std::string>> DataURL(const std::string& url) {
  static constexpr char kPrefix[] = "data:";
  static constexpr char kBase64[] = ";base64,";
  if (!url.starts_with(kPrefix)) {
    return std::nullopt;
  }
  size_t marker = url.find(kBase64);
  if (marker == std::string::npos) {
    return std::nullopt;
  }
  std::string body;
  if (!base::Base64Decode(std::string_view(url).substr(marker + sizeof(kBase64) - 1), &body)) {
    return std::nullopt;
  }
  return std::make_pair(url.substr(sizeof(kPrefix) - 1, marker - (sizeof(kPrefix) - 1)), std::move(body));
}

ContentFilter& Filter() {
  static ContentFilter filter;
  return filter;
}

// The sequence every filter checks its requests on, away from the UI thread
// the platform's interface shares.
scoped_refptr<base::SequencedTaskRunner> FilterSequence() {
  static base::NoDestructor<scoped_refptr<base::SequencedTaskRunner>> sequence(
      base::ThreadPool::CreateSequencedTaskRunner({base::TaskPriority::USER_BLOCKING}));
  return *sequence;
}

// What the content filter calls a request. A main frame's or a fenced frame's
// own document is never filtered. Only its resource type tells a beacon or a
// link's ping from a script's own fetch.
std::optional<uint8_t> KindOf(const network::ResourceRequest& request) {
  using Destination = network::mojom::RequestDestination;
  const Destination destination = request.destination;
  if (request.resource_type == static_cast<int>(blink::mojom::ResourceType::kPing)) {
    return OHM_CONTENT_FILTER_PING;
  }
  switch (destination) {
    case Destination::kDocument:
    case Destination::kFencedframe:
      return std::nullopt;
    case Destination::kFrame:
    case Destination::kIframe:
      return OHM_CONTENT_FILTER_SUBDOCUMENT;
    case Destination::kScript:
    case Destination::kWorker:
    case Destination::kSharedWorker:
    case Destination::kServiceWorker:
      return OHM_CONTENT_FILTER_SCRIPT;
    case Destination::kStyle:
      return OHM_CONTENT_FILTER_STYLESHEET;
    case Destination::kImage:
      return OHM_CONTENT_FILTER_IMAGE;
    case Destination::kFont:
      return OHM_CONTENT_FILTER_FONT;
    case Destination::kAudio:
    case Destination::kVideo:
    case Destination::kTrack:
      return OHM_CONTENT_FILTER_MEDIA;
    case Destination::kObject:
    case Destination::kEmbed:
      return OHM_CONTENT_FILTER_OBJECT;
    case Destination::kReport:
      return OHM_CONTENT_FILTER_CSP_REPORT;
    case Destination::kEmpty:
      return OHM_CONTENT_FILTER_XMLHTTPREQUEST;
    default:
      return OHM_CONTENT_FILTER_OTHER;
  }
}

uint8_t MethodOf(const std::string& method) {
  if (method == "GET") return OHM_CONTENT_FILTER_GET;
  if (method == "POST") return OHM_CONTENT_FILTER_POST;
  if (method == "HEAD") return OHM_CONTENT_FILTER_HEAD;
  if (method == "PUT") return OHM_CONTENT_FILTER_PUT;
  if (method == "DELETE") return OHM_CONTENT_FILTER_DELETE;
  if (method == "OPTIONS") return OHM_CONTENT_FILTER_OPTIONS;
  if (method == "PATCH") return OHM_CONTENT_FILTER_PATCH;
  if (method == "CONNECT") return OHM_CONTENT_FILTER_CONNECT;
  return OHM_CONTENT_FILTER_METHOD_OTHER;
}

ohm_content_filter_text_t Text(const std::string& text) {
  return {reinterpret_cast<const uint8_t*>(text.data()), text.size()};
}

// The page a factory's requests belong to: its filter, the document they count
// for, and the address of the top-level page.
struct Asker {
  scoped_refptr<PageFilter> filter;
  uint64_t document;
  std::string top;
};

// What a request asks for, or the request a redirect makes of it.
struct Asked {
  GURL url;
  std::string method;
  std::optional<uint8_t> kind;
  std::optional<url::Origin> initiator;
};

// What the filter in force decides for `asked` of a page that shows `top`,
// the top-level page the request belongs to, as Brave passes it: a filter's
// `$domain` and `$third-party` options and the site's own rules are about
// that page, never the frame that asks. A request of a page that blocks
// nothing, or one before the core's filter is found, goes through.
Verdict Decide(const Asked& asked, const PageFilter& page, const std::string& top) {
  const ohm_content_filter_slot_t* slot = Filter().slot.load();
  const SlotCheck check = Filter().check.load();
  const BufferFree free = Filter().free.load();
  if (!slot || !check || !free || !page.Blocks() || !asked.kind) return {};
  if (!asked.url.SchemeIsHTTPOrHTTPS() && !asked.url.SchemeIsWSOrWSS()) return {};
  const std::string& url = asked.url.possibly_invalid_spec();
  const std::string source = !top.empty()       ? top
                             : asked.initiator ? asked.initiator->GetURL().possibly_invalid_spec()
                                               : url;
  const ohm_content_filter_request_t request{Text(url), Text(source), *asked.kind, MethodOf(asked.method)};
  ohm_content_filter_decision_t decision{OHM_CONTENT_FILTER_ALLOW};
  ohm_content_filter_buffer_t redirect{nullptr, 0};
  if (check(slot, &request, &decision, &redirect) != OHM_CONTENT_FILTER_OK) return {};
  Verdict verdict{decision.verdict, {}};
  if (redirect.bytes) {
    verdict.redirect.assign(reinterpret_cast<const char*>(redirect.bytes), redirect.length);
    free(&redirect);
  }
  return verdict;
}

// The same, counting for `asker`'s document a request the filter stops. On the
// filter sequence.
Verdict Check(const Asked& asked, const Asker& asker) {
  Verdict verdict = Decide(asked, *asker.filter, asker.top);
  if (verdict.verdict != OHM_CONTENT_FILTER_ALLOW) {
    asker.filter->Count(asker.document, asked.url.GetHost());
  }
  return verdict;
}

// Answers `client` for a request or hop the filter did not allow: with the
// resource it redirects to, for anything but a frame, or as blocked.
void Refuse(network::mojom::URLLoaderClient& client, const Verdict& verdict, const Asked& asked) {
  if (verdict.verdict == OHM_CONTENT_FILTER_REDIRECT && asked.kind != OHM_CONTENT_FILTER_SUBDOCUMENT) {
    if (auto resource = DataURL(verdict.redirect)) {
      Serve(client, resource->first, resource->second);
      return;
    }
  }
  client.OnComplete(network::URLLoaderCompletionStatus(net::ERR_BLOCKED_BY_CLIENT));
}

// One request the filter let through, between its client and the loader that
// serves it. Each redirect it is about to follow is checked as the request it
// becomes, so an address that redirects to a blocked one fails there. It
// lives on the filter sequence and goes away when the page lets go of the
// request or the loader that serves it has said all it will.
class FilteringLoader final : public network::mojom::URLLoader, public network::mojom::URLLoaderClient {
 public:
  static void Start(network::mojom::URLLoaderFactory& target,
                    mojo::PendingReceiver<network::mojom::URLLoader> loader,
                    int32_t request_id,
                    uint32_t options,
                    const network::ResourceRequest& request,
                    mojo::PendingRemote<network::mojom::URLLoaderClient> client,
                    const net::MutableNetworkTrafficAnnotationTag& annotation,
                    Asked asked,
                    Asker asker) {
    auto* filtering = new FilteringLoader(std::move(loader), std::move(client), std::move(asked), std::move(asker));
    target.CreateLoaderAndStart(filtering->target_loader_.BindNewPipeAndPassReceiver(), request_id, options, request,
                                filtering->target_client_.BindNewPipeAndPassRemote(), annotation);
    // The loader that serves the request may close its pipe before its
    // client pipe delivers the completion, so only the client pipe's end,
    // after everything it carried, ends the request on that side.
    filtering->target_client_.set_disconnect_handler(
        base::BindOnce(&FilteringLoader::Gone, base::Unretained(filtering)));
  }

  FilteringLoader(const FilteringLoader&) = delete;
  FilteringLoader& operator=(const FilteringLoader&) = delete;

  // network::mojom::URLLoader:
  void FollowRedirect(network::HttpRequestHeadersUpdateParams headers_update_params,
                      const std::optional<GURL>& new_url) override {
    target_loader_->FollowRedirect(std::move(headers_update_params), new_url);
  }

  void SetPriority(net::RequestPriority priority, int32_t intra_priority_value) override {
    target_loader_->SetPriority(priority, intra_priority_value);
  }

  // network::mojom::URLLoaderClient:
  void OnReceiveEarlyHints(network::mojom::EarlyHintsPtr early_hints) override {
    client_->OnReceiveEarlyHints(std::move(early_hints));
  }

  void OnReceiveResponse(network::mojom::URLResponseHeadPtr head,
                         mojo::ScopedDataPipeConsumerHandle body,
                         std::optional<mojo_base::BigBuffer> cached_metadata) override {
    client_->OnReceiveResponse(std::move(head), std::move(body), std::move(cached_metadata));
  }

  void OnReceiveRedirect(const net::RedirectInfo& redirect_info, network::mojom::URLResponseHeadPtr head) override {
    asked_.url = redirect_info.new_url;
    asked_.method = redirect_info.new_method;
    const Verdict verdict = Check(asked_, asker_);
    if (verdict.verdict != OHM_CONTENT_FILTER_ALLOW) {
      Refuse(*client_, verdict, asked_);
      Gone();
      return;
    }
    client_->OnReceiveRedirect(redirect_info, std::move(head));
  }

  void OnUploadProgress(int64_t current_position, int64_t total_size, OnUploadProgressCallback callback) override {
    client_->OnUploadProgress(current_position, total_size, std::move(callback));
  }

  void OnTransferSizeUpdated(int32_t transfer_size_diff) override {
    client_->OnTransferSizeUpdated(transfer_size_diff);
  }

  void OnComplete(const network::URLLoaderCompletionStatus& status) override { client_->OnComplete(status); }

 private:
  FilteringLoader(mojo::PendingReceiver<network::mojom::URLLoader> loader,
                  mojo::PendingRemote<network::mojom::URLLoaderClient> client,
                  Asked asked,
                  Asker asker)
      : loader_receiver_(this, std::move(loader)),
        client_(std::move(client)),
        asked_(std::move(asked)),
        asker_(std::move(asker)) {
    loader_receiver_.set_disconnect_handler(base::BindOnce(&FilteringLoader::Gone, base::Unretained(this)));
  }

  ~FilteringLoader() override = default;

  void Gone() { delete this; }

  mojo::Receiver<network::mojom::URLLoader> loader_receiver_;
  mojo::Remote<network::mojom::URLLoaderClient> client_;
  mojo::Remote<network::mojom::URLLoader> target_loader_;
  mojo::Receiver<network::mojom::URLLoaderClient> target_client_{this};
  Asked asked_;
  const Asker asker_;
};

// A factory in front of the one a page's document or frame navigation would
// use, which fails each request the content filter blocks and hands the rest
// on unchanged. It lives on the filter sequence and goes away with its last
// pipe.
class FilteringFactory final : public network::mojom::URLLoaderFactory {
 public:
  static void Start(mojo::PendingReceiver<network::mojom::URLLoaderFactory> receiver,
                    mojo::PendingRemote<network::mojom::URLLoaderFactory> target,
                    Asker asker) {
    new FilteringFactory(std::move(receiver), std::move(target), std::move(asker));
  }

  FilteringFactory(const FilteringFactory&) = delete;
  FilteringFactory& operator=(const FilteringFactory&) = delete;

  void CreateLoaderAndStart(mojo::PendingReceiver<network::mojom::URLLoader> loader,
                            int32_t request_id,
                            uint32_t options,
                            const network::ResourceRequest& request,
                            mojo::PendingRemote<network::mojom::URLLoaderClient> client,
                            const net::MutableNetworkTrafficAnnotationTag& annotation) override {
    Asked asked{request.url, request.method, KindOf(request), request.request_initiator};
    const Verdict verdict = Check(asked, asker_);
    if (verdict.verdict != OHM_CONTENT_FILTER_ALLOW) {
      mojo::Remote<network::mojom::URLLoaderClient> refused(std::move(client));
      Refuse(*refused, verdict, asked);
      return;
    }
    // A request whose redirects could be blocked passes through a loader
    // that checks each of them; the rest go straight on.
    if (asker_.filter->Blocks() && asked.kind) {
      FilteringLoader::Start(*target_, std::move(loader), request_id, options, request, std::move(client), annotation,
                             std::move(asked), asker_);
      return;
    }
    target_->CreateLoaderAndStart(std::move(loader), request_id, options, request, std::move(client), annotation);
  }

  void Clone(mojo::PendingReceiver<network::mojom::URLLoaderFactory> receiver) override {
    receivers_.Add(this, std::move(receiver));
  }

 private:
  FilteringFactory(mojo::PendingReceiver<network::mojom::URLLoaderFactory> receiver,
                   mojo::PendingRemote<network::mojom::URLLoaderFactory> target,
                   Asker asker)
      : target_(std::move(target)), asker_(std::move(asker)) {
    receivers_.Add(this, std::move(receiver));
    receivers_.set_disconnect_handler(
        base::BindRepeating(&FilteringFactory::ReceiverGone, base::Unretained(this)));
    target_.set_disconnect_handler(base::BindOnce(&FilteringFactory::TargetGone, base::Unretained(this)));
  }

  ~FilteringFactory() override = default;

  void ReceiverGone() {
    if (receivers_.empty()) delete this;
  }

  void TargetGone() { delete this; }

  mojo::ReceiverSet<network::mojom::URLLoaderFactory> receivers_;
  mojo::Remote<network::mojom::URLLoaderFactory> target_;
  const Asker asker_;
};

// The top-level page the requests of a page's own factory belong to: the top
// frame of the document it serves, or the page around the frame that
// navigates or runs the worker. A main frame's own navigation has none.
std::string TopLevelURL(content::RenderFrameHost* frame,
                        content::ContentBrowserClient::URLLoaderFactoryType type,
                        const net::IsolationInfo& isolation_info) {
  std::optional<url::Origin> top = isolation_info.top_frame_origin();
  if (!top && (frame->GetParentOrOuterDocument() ||
               type != content::ContentBrowserClient::URLLoaderFactoryType::kNavigation)) {
    top = frame->GetOutermostMainFrame()->GetLastCommittedOrigin();
  }
  if (!top) return {};
  const GURL url = top->GetTupleOrPrecursorTupleIfOpaque().GetURL();
  return url.is_valid() ? url.spec() : std::string();
}

// The filters of the sites whose shared and service workers run, by profile
// and site, for as long as a worker of theirs loads through one. On the UI
// thread.
using SiteFilters = std::map<std::pair<std::string, url::Origin>, scoped_refptr<PageFilter>>;

SiteFilters& WorkerFilters() {
  static base::NoDestructor<SiteFilters> filters;
  return *filters;
}

// The page that shows the site at `origin` in the profile `profile`, one on
// screen before the others, or nullptr.
EnginePage* PageShowing(const std::string& profile, const url::Origin& origin) {
  EnginePage* showing = nullptr;
  for (EnginePage* page : EngineBinding::Get().LivePages()) {
    content::WebContents* contents = page->web_contents();
    if (contents->GetBrowserContext()->UniqueId() != profile ||
        contents->GetPrimaryMainFrame()->GetLastCommittedOrigin() != origin) {
      continue;
    }
    showing = page;
    if (contents->GetVisibility() == content::Visibility::VISIBLE) break;
  }
  return showing;
}

// The filter for a worker without a page of its own, which `initiator` runs in
// `context` for the site `isolation_info` names: whether it blocks is the
// core's answer for that site in the profile. Null in a profile no page of
// Ohm's shows, and for an extension's worker.
std::optional<Asker> WorkerAsker(content::BrowserContext& context,
                                 const url::Origin& initiator,
                                 const net::IsolationInfo& isolation_info) {
  const std::optional<url::Origin>& top = isolation_info.top_frame_origin();
  const url::Origin site =
      top && net::SchemefulSite(*top) != net::SchemefulSite(initiator) ? *top : initiator;
  const GURL url = site.GetURL();
  if (!url.SchemeIsHTTPOrHTTPS()) return std::nullopt;
  const std::string profile = context.UniqueId();
  SiteFilters& filters = WorkerFilters();
  std::erase_if(filters, [](const auto& kept) { return kept.second->HasOneRef(); });
  scoped_refptr<PageFilter>& filter = filters[{profile, site}];
  if (!filter) {
    const auto pages = EngineBinding::Get().LivePages();
    const auto page = std::ranges::find_if(
        pages, [&](EnginePage* live) { return live->web_contents()->GetBrowserContext() == &context; });
    if (page == pages.end()) {
      filters.erase({profile, site});
      return std::nullopt;
    }
    filter = base::MakeRefCounted<PageFilter>(base::BindRepeating(
        [](const std::string& showing, const url::Origin& at, uint64_t, const BlockedHosts& hosts) {
          if (EnginePage* shown = PageShowing(showing, at)) {
            shown->Blocked(shown->RequestFilter()->document(), hosts);
          }
        },
        profile, site));
    filter->SetBlocks(EngineBinding::Get().BlocksContent((*page)->id(), url));
  }
  return Asker{filter, 0, url.spec()};
}

}  // namespace

PageFilter::PageFilter(Report report) : report_(std::move(report)) {}

PageFilter::~PageFilter() = default;

void PageFilter::Count(uint64_t document, const std::string& host) {
  if (document != counted_document_) {
    Send();
    counted_document_ = document;
  }
  ++counted_[host];
  if (report_due_) return;
  report_due_ = true;
  FilterSequence()->PostDelayedTask(FROM_HERE, base::BindOnce(
                                                   [](scoped_refptr<PageFilter> filter) {
                                                     filter->report_due_ = false;
                                                     filter->Send();
                                                   },
                                                   base::WrapRefCounted(this)),
                                    kReportInterval);
}

void PageFilter::Send() {
  if (counted_.empty()) return;
  content::GetUIThreadTaskRunner({})->PostTask(
      FROM_HERE, base::BindOnce(report_, counted_document_, std::exchange(counted_, {})));
}

void FilterRequests(content::BrowserContext* context,
                    content::RenderFrameHost* frame,
                    content::ContentBrowserClient::URLLoaderFactoryType type,
                    const url::Origin& initiator,
                    const net::IsolationInfo& isolation_info,
                    network::URLLoaderFactoryBuilder& builder) {
  using Type = content::ContentBrowserClient::URLLoaderFactoryType;
  if (!IsEnabled()) return;
  std::optional<Asker> asker;
  switch (type) {
    case Type::kNavigation:
    case Type::kDocumentSubResource:
    case Type::kWorkerMainResource:
    case Type::kWorkerSubResource:
    case Type::kServiceWorkerSubResource:
    case Type::kPrefetch:
    case Type::kEarlyHints:
      if (!frame) {
        if (context) asker = WorkerAsker(*context, initiator, isolation_info);
      } else if (EnginePage* page = EngineBinding::Get().PageFor(content::WebContents::FromRenderFrameHost(frame))) {
        asker = Asker{page->RequestFilter(), page->RequestFilter()->document(), TopLevelURL(frame, type, isolation_info)};
      }
      break;
    // A download the person keeps, a service worker's own script, which its
    // site cannot run without, and the developer tools.
    case Type::kDownload:
    case Type::kServiceWorkerScript:
    case Type::kDevTools:
      break;
  }
  if (!asker) return;
  auto [receiver, target] = builder.Append();
  FilterSequence()->PostTask(FROM_HERE, base::BindOnce(&FilteringFactory::Start, std::move(receiver),
                                                       std::move(target), *std::move(asker)));
}

void BlockInWorkers(content::BrowserContext& context, const url::Origin& origin, bool blocks) {
  const auto kept = WorkerFilters().find({context.UniqueId(), origin});
  if (kept != WorkerFilters().end()) kept->second->SetBlocks(blocks);
}

bool FiltersWebSockets(content::RenderFrameHost* frame) {
  EnginePage* page = IsEnabled() && frame
                         ? EngineBinding::Get().PageFor(content::WebContents::FromRenderFrameHost(frame))
                         : nullptr;
  return page && page->RequestFilter()->Blocks();
}

bool FilterWebSocket(content::RenderFrameHost* frame,
                     const GURL& url,
                     const std::optional<std::string>& user_agent,
                     content::ContentBrowserClient::WebSocketFactory& factory,
                     mojo::PendingRemote<network::mojom::WebSocketHandshakeClient>& client,
                     content::ContentBrowserClient::WebSocketOptions& options) {
  if (!FiltersWebSockets(frame)) return false;
  const scoped_refptr<PageFilter> filter =
      EngineBinding::Get().PageFor(content::WebContents::FromRenderFrameHost(frame))->RequestFilter();
  const Asked asked{url, net::HttpRequestHeaders::kGetMethod, OHM_CONTENT_FILTER_WEBSOCKET,
                    frame->GetLastCommittedOrigin()};
  const std::string top = frame->GetOutermostMainFrame()->GetLastCommittedOrigin().GetURL().spec();
  if (Decide(asked, *filter, top).verdict != OHM_CONTENT_FILTER_ALLOW) {
    FilterSequence()->PostTask(
        FROM_HERE, base::BindOnce(&PageFilter::Count, filter, filter->document(), url.GetHost()));
    // The page hears that the connection failed.
    client.reset();
    return true;
  }
  auto* web_request =
      extensions::BrowserContextKeyedAPIFactory<extensions::WebRequestAPI>::Get(frame->GetBrowserContext());
  if (web_request && web_request->MayHaveProxiesForFrame(frame)) return false;
  std::vector<network::mojom::HttpHeaderPtr> headers;
  if (user_agent) {
    headers.push_back(network::mojom::HttpHeader::New(net::HttpRequestHeaders::kUserAgent, *user_agent));
  }
  std::move(factory).Run(url, std::move(headers), std::move(client), mojo::NullRemote(),
                         std::move(options.header_client));
  return true;
}

namespace {

// An export of the core's library, which the process has loaded: the Mac's
// UI framework links it, and Windows' desktop host loads it by name.
void* CoreExport(const char* name) {
#if BUILDFLAG(IS_WIN)
  HMODULE core = ::GetModuleHandleW(L"OhmKernel.Native.dll");
  return core ? reinterpret_cast<void*>(::GetProcAddress(core, name)) : nullptr;
#else
  return dlsym(RTLD_DEFAULT, name);
#endif
}

}  // namespace

void UseContentFilter(uint64_t app) {
  if (Filter().check.load()) return;
  // The core's library exports them: the slot's address through the app, the
  // check every request goes through, and the release of a redirect it hands.
  auto slot_address = reinterpret_cast<SlotAddress>(CoreExport("ohm_app_content_filter_slot"));
  auto check = reinterpret_cast<SlotCheck>(CoreExport("ohm_content_filter_slot_check_redirect"));
  auto free = reinterpret_cast<BufferFree>(CoreExport("ohm_content_filter_buffer_free"));
  void* slot = nullptr;
  if (!slot_address || !check || !free || slot_address(app, &slot) != OHM_OK || !slot) return;
  Filter().slot.store(static_cast<const ohm_content_filter_slot_t*>(slot));
  Filter().free.store(free);
  Filter().check.store(check);
}

}  // namespace ohm
