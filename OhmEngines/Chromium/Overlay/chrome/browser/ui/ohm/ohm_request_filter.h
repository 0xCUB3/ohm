#ifndef CHROME_BROWSER_UI_OHM_OHM_REQUEST_FILTER_H_
#define CHROME_BROWSER_UI_OHM_OHM_REQUEST_FILTER_H_

#include <atomic>
#include <cstdint>
#include <map>
#include <optional>
#include <string>

#include "base/functional/callback.h"
#include "base/memory/ref_counted.h"
#include "content/public/browser/content_browser_client.h"
#include "mojo/public/cpp/bindings/pending_remote.h"
#include "services/network/public/mojom/websocket.mojom-forward.h"

class GURL;

namespace content {
class BrowserContext;
class RenderFrameHost;
}

namespace net {
class IsolationInfo;
}

namespace network {
class URLLoaderFactoryBuilder;
}

namespace url {
class Origin;
}

namespace ohm {

// How many requests the filter stopped, by the host each was for.
using BlockedHosts = std::map<std::string, int32_t>;

// Whether a page, or a site's workers, block ads and trackers, and what they
// stopped. The core decides once per navigation, on the UI thread; the request
// filter reads it, and counts, on its own sequence.
class PageFilter final : public base::RefCountedThreadSafe<PageFilter> {
 public:
  // Hears on the UI thread, a few times a second at most, what the document a
  // number names had stopped since the last report.
  using Report = base::RepeatingCallback<void(uint64_t document, const BlockedHosts& hosts)>;

  explicit PageFilter(Report report);
  PageFilter(const PageFilter&) = delete;
  PageFilter& operator=(const PageFilter&) = delete;

  void SetBlocks(bool blocks) { blocks_.store(blocks, std::memory_order_relaxed); }
  bool Blocks() const { return blocks_.load(std::memory_order_relaxed); }
  // The page is about to show another document, whose requests count apart
  // from those of the document it leaves.
  void BeginDocument() { document_.fetch_add(1, std::memory_order_relaxed); }
  uint64_t document() const { return document_.load(std::memory_order_relaxed); }

  // Counts a request for `host` that the filter stopped in `document`. On the
  // filter sequence.
  void Count(uint64_t document, const std::string& host);

 private:
  friend class base::RefCountedThreadSafe<PageFilter>;
  ~PageFilter();

  void Send();

  std::atomic<bool> blocks_{false};
  std::atomic<uint64_t> document_{0};
  const Report report_;
  // What waits for the next report, on the filter sequence.
  uint64_t counted_document_ = 0;
  BlockedHosts counted_;
  bool report_due_ = false;
};

// Puts Ohm's request filter in front of the factory `builder` makes for a Ohm
// page's document, for a navigation of one of its frames, or for a worker of a
// site a Ohm profile shows. Each request the core's content filter blocks
// fails with ERR_BLOCKED_BY_CLIENT, and one it redirects to a replacement
// resource is answered with that resource; each redirect a request it allows
// is about to follow is checked the same way. The filter judges each request
// as part of the top-level page, which `isolation_info` names for a document's
// requests; a shared or service worker, which has no page of its own, blocks
// as its site does. The check runs on a sequence of its own, through the
// core's slot, without the core's locks or managed code; a top-level document
// is never blocked. Factories for anything else are left alone.
void FilterRequests(content::BrowserContext* context,
                    content::RenderFrameHost* frame,
                    content::ContentBrowserClient::URLLoaderFactoryType type,
                    const url::Origin& initiator,
                    const net::IsolationInfo& isolation_info,
                    network::URLLoaderFactoryBuilder& builder);

// The core decided whether a page of `context` blocks on the site at `origin`,
// which it is about to show, so the workers the site already runs do the same.
void BlockInWorkers(content::BrowserContext& context, const url::Origin& origin, bool blocks);

// Whether `FilterWebSocket` decides the WebSockets of `frame`'s document.
bool FiltersWebSockets(content::RenderFrameHost* frame);
// Refuses the WebSocket `frame`'s document opens to `url` when the content
// filter blocks it, and connects one no extension watches. Answers false,
// having taken nothing, for one an extension's own proxy connects.
bool FilterWebSocket(content::RenderFrameHost* frame,
                     const GURL& url,
                     const std::optional<std::string>& user_agent,
                     content::ContentBrowserClient::WebSocketFactory& factory,
                     mojo::PendingRemote<network::mojom::WebSocketHandshakeClient>& client,
                     content::ContentBrowserClient::WebSocketOptions& options);

// Finds the core's content filter for `app`, once: the slot's address, which
// the core answers, and the check its library exports. Until it is found, or
// while the core has no filter in force, every request goes through.
void UseContentFilter(uint64_t app);

}  // namespace ohm

#endif  // CHROME_BROWSER_UI_OHM_OHM_REQUEST_FILTER_H_
