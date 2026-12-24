#ifndef CHROME_BROWSER_UI_OHM_OHM_ENGINE_SCRIPTLETS_H_
#define CHROME_BROWSER_UI_OHM_OHM_ENGINE_SCRIPTLETS_H_

#include "chrome/browser/ui/ohm/ohm_engine_contract.h"

namespace content {
class NavigationHandle;
}  // namespace content

namespace ohm {

// Gives the document a frame of a Ohm page is about to commit the content
// filter's scriptlets, which run as it starts, before the page's own scripts:
// some in the page's own world and the others in a world of Ohm's that the
// page's scripts can't reach. The frame's renderer keeps them, so none cross
// the process boundary again until another document commits in it. With empty
// scriptlets, the frame runs none.
void UseScriptlets(content::NavigationHandle* navigation, const engine::DocumentScriptlets& scriptlets);

}  // namespace ohm

#endif  // CHROME_BROWSER_UI_OHM_OHM_ENGINE_SCRIPTLETS_H_
