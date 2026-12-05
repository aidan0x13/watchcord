//
//  watchcordApp.swift
//  watchcord Watch App
//
//  Created by Aidan Leuenberger on 10/16/26.
//

import SwiftUI

@main
struct watchcord_Watch_AppApp: App {
    @State private var store = DiscordStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .task { store.start() }
        }
        .onChange(of: scenePhase) { _, phase in
            store.scenePhaseChanged(active: phase == .active)
        }
    }
}
