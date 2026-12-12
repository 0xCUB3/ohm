using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The semantic destination a measured sidebar aim names. Each case resolves
/// itself to the existing `SidebarDrop` intent on the commit's own basis.
[ContractUnion]
public abstract record SidebarLandingPlace {
    #region Abstract Methods

    /// The `SidebarDrop` intent that lands `placement` at this destination in
    /// `workspace` on `turn`'s basis.
    internal abstract SidebarDrop Drop(PlaceSidebarLift placement, NativeSessionAuthority workspace, SessionTurn turn);

    #endregion
}
