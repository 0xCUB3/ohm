#ifndef CONTENT_PUBLIC_BROWSER_OHM_SURFACE_HISTORY_SWIPE_H_
#define CONTENT_PUBLIC_BROWSER_OHM_SURFACE_HISTORY_SWIPE_H_

#include "base/functional/callback_forward.h"
#include "content/common/content_export.h"

namespace content {

class WebContents;

// Reports signed progress toward a history step (negative is Back). Zero
// clears the affordance; completion requests one step on the originating page.
using OhmSurfaceHistorySwipe =
    base::RepeatingCallback<void(WebContents*, float progress, bool complete)>;

CONTENT_EXPORT void SetOhmSurfaceHistorySwipe(
    WebContents* contents,
    OhmSurfaceHistorySwipe report);

}  // namespace content

#endif  // CONTENT_PUBLIC_BROWSER_OHM_SURFACE_HISTORY_SWIPE_H_
