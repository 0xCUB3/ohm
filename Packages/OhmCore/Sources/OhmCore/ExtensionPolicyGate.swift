import Foundation

/// Policy state machine governing extension installation, Private Space opt-in, and host permissions.
public struct ExtensionPolicyGate: Sendable, Equatable, Codable {
    public var extensionInstalled: Bool = false
    public var extensionEnabled: Bool = false
    public var isPrivateSpace: Bool = false
    public var allowedInPrivate: Bool = false
    public var hasHostPermission: Bool = false
    public var extensionActive: Bool = false

    public init() {}

    // gdp: law Private space requires explicit opt-in: (isPrivateSpace && !allowedInPrivate) implies !extensionActive
    // gdp: law Disabled extension is never active: !extensionEnabled implies !extensionActive
    // gdp: law Uninstalled extension clears active state and host permissions: !extensionInstalled implies (!extensionActive && !hasHostPermission)
    // gdp: law Active extension requires installed and enabled state: extensionActive implies (extensionInstalled && extensionEnabled)

    public mutating func install(enabled: Bool, allowedInPrivate: Bool, grantHostPermission: Bool) {
        extensionInstalled = true
        extensionEnabled = enabled
        self.allowedInPrivate = allowedInPrivate
        hasHostPermission = grantHostPermission
        extensionActive = enabled && (!isPrivateSpace || allowedInPrivate)
    }

    public mutating func setEnabled(_ enabled: Bool) {
        if extensionInstalled {
            extensionEnabled = enabled
            extensionActive = enabled && (!isPrivateSpace || allowedInPrivate)
        } else {
            extensionEnabled = false
            extensionActive = false
        }
    }

    public mutating func setAllowedInPrivate(_ allowed: Bool) {
        allowedInPrivate = allowed
        if extensionInstalled && extensionEnabled {
            extensionActive = !isPrivateSpace || allowed
        } else {
            extensionActive = false
        }
    }

    public mutating func enterSpace(isPrivate: Bool) {
        isPrivateSpace = isPrivate
        if extensionInstalled && extensionEnabled {
            extensionActive = !isPrivate || allowedInPrivate
        } else {
            extensionActive = false
        }
    }

    public mutating func revokePermissions() {
        hasHostPermission = false
    }

    public mutating func uninstall() {
        extensionInstalled = false
        extensionEnabled = false
        allowedInPrivate = false
        hasHostPermission = false
        extensionActive = false
    }
}
