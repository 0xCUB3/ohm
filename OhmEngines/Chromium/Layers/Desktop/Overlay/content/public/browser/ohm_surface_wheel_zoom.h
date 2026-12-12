#ifndef CONTENT_PUBLIC_BROWSER_OHM_SURFACE_WHEEL_ZOOM_H_
#define CONTENT_PUBLIC_BROWSER_OHM_SURFACE_WHEEL_ZOOM_H_

#include "base/functional/callback_forward.h"
#include "content/common/content_export.h"

namespace content {

class WebContents;

// Runs the host's page zoom command after the page leaves Ctrl+wheel
// unhandled. The source is the page that received the wheel.
CONTENT_EXPORT void SetOhmSurfaceWheelZoom(
    WebContents* contents,
    base::RepeatingCallback<void(WebContents*, bool zoom_in)> step);

}  // namespace content

#endif  // CONTENT_PUBLIC_BROWSER_OHM_SURFACE_WHEEL_ZOOM_H_
