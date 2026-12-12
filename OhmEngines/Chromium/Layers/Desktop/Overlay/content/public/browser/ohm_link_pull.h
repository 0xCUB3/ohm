#ifndef CONTENT_PUBLIC_BROWSER_OHM_LINK_PULL_H_
#define CONTENT_PUBLIC_BROWSER_OHM_LINK_PULL_H_

#include "content/common/content_export.h"

namespace gfx {
class Point;
}

namespace content {
struct DropData;
class WebContents;

// A mouse drag that passed Aura's data-control and native input checks.
using OhmLinkPull = bool (*)(WebContents*, const DropData&, const gfx::Point&);
CONTENT_EXPORT void SetOhmLinkPull(OhmLinkPull callback);
}  // namespace content

#endif  // CONTENT_PUBLIC_BROWSER_OHM_LINK_PULL_H_
