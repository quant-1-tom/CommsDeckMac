//
//  LoginItemModel.swift
//  CommsDeck
//
//  Whether Comms Deck opens when you log in. The switch is on the Settings screen. macOS may
//  ask you to approve it in System Settings > General > Login Items the first time.
//

import Foundation
import ServiceManagement

@MainActor
final class LoginItemModel: ObservableObject {

    @Published private(set) var isOn: Bool
    /// Set when macOS refuses the change, or needs approval. Nil otherwise.
    @Published private(set) var message: String?

    init() {
        isOn = SMAppService.mainApp.status == .enabled
    }

    func set(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            message = nil
        } catch {
            message = "Could not change the login item. \(error.localizedDescription)"
        }
        refresh()
    }

    func refresh() {
        let status = SMAppService.mainApp.status
        isOn = status == .enabled
        if status == .requiresApproval {
            message = "Approve Comms Deck in System Settings, under General, Login Items."
        }
    }
}
