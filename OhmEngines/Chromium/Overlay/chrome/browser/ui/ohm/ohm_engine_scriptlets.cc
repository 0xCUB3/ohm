#include "chrome/browser/ui/ohm/ohm_engine_scriptlets.h"

#include <utility>

#include "base/strings/utf_string_conversions.h"
#include "chrome/browser/ui/ohm/ohm_chrome_hooks.h"
#include "components/js_injection/common/interfaces.mojom.h"
#include "components/origin_matcher/origin_matcher.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/common/isolated_world_ids.h"
#include "mojo/public/cpp/bindings/associated_remote.h"
#include "third_party/blink/public/common/associated_interfaces/associated_interface_provider.h"

namespace ohm {

namespace {

// The scripts a frame keeps for the content filter, one for each world,
// replaced with each document.
constexpr int32_t kPageScriptletsID = 1;
constexpr int32_t kIsolatedScriptletsID = 2;

}  // namespace

void UseScriptlets(content::NavigationHandle* navigation, const engine::DocumentScriptlets& scriptlets) {
  content::RenderFrameHost* frame = navigation->GetRenderFrameHost();
  if (!frame || !frame->IsRenderFrameLive()) {
    return;
  }
  mojo::AssociatedRemote<js_injection::mojom::JsCommunication> renderer;
  frame->GetRemoteAssociatedInterfaces()->GetInterface(&renderer);
  const auto use = [&renderer](int32_t id, const std::string& source, int32_t world) {
    renderer->RemovePersistentJavaScript(id);
    if (source.empty()) {
      return;
    }
    // The frame runs it for whichever document commits next, which is this one.
    origin_matcher::OriginMatcher every_origin;
    every_origin.AddRuleFromString("*");
    renderer->AddPersistentJavaScript(js_injection::mojom::JavaScriptExecutable::New(
        id, base::UTF8ToUTF16(source), std::move(every_origin),
        js_injection::mojom::DocumentInjectionTime::kDocumentStart, world));
  };
  use(kPageScriptletsID, scriptlets.page, content::ISOLATED_WORLD_ID_GLOBAL);
  use(kIsolatedScriptletsID, scriptlets.isolated, kScriptletWorldID);
}

}  // namespace ohm
