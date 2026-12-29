struct HandoffAccess {
    // gdp: law Private windows never offer a page: isPrivate implies !result
    // gdp: law Locked Spaces never offer a page: locked implies !result
    // gdp: law Isolated launches never offer a page: isolated implies !result
    // gdp: law Only the active window offers a page: !active implies !result
    func permits(active: Bool, isPrivate: Bool, locked: Bool, isolated: Bool) -> Bool {
        return active && !isPrivate && !locked && !isolated
    }
}
