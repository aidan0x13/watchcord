//
//  watchcordApp.swift
//  watchcord
//
//  Created by Aidan Leuenberger on 10/16/26.
//

import SwiftUI

@main
struct watchcordApp: App {
    // Activated in init so background launches can answer the watch's token request.
    private let sync: PhoneTokenSync

    init() {
        let s = PhoneTokenSync()
        s.activate()
        sync = s
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(sync)
        }
    }
}
