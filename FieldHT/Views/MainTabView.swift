//
//  MainTabView.swift
//  FieldHT
//
//  Created by Benjamin Faershtein on 12/13/25.
//

import SwiftUI
import SwiftData

struct MainTabView: View {
    @EnvironmentObject private var radioManager: RadioManager

    private enum Page: Hashable {
        case radio, channels, connect, settings
    }

    @State private var page: Page = .radio

    var body: some View {
        TabView(selection: $page) {
            tabContainer {
                RadioControlView(openConnect: { page = .connect })
            }
            .tabItem {
                Label("Radio", image: "UVProOutline")
            }
            .tag(Page.radio)

            tabContainer {
                if let controller = radioManager.radioController, radioManager.isConnected {
                    ChannelListView(radioController: controller)
                } else {
                    ContentUnavailableView {
                        Label("Connect a Radio", systemImage: "list.number")
                    } description: {
                        Text("Connect your radio to view and program channels.")
                    } actions: {
                        Button("Open Connect") { page = .connect }
                            .buttonStyle(.borderedProminent)
                    }
                    .navigationTitle("Channels")
                }
            }
            .tabItem {
                Label("Channels", systemImage: "list.number")
            }
            .tag(Page.channels)

            tabContainer {
                ConnectView()
            }
            .tabItem {
                Label("Connect", systemImage: "antenna.radiowaves.left.and.right")
            }
            .tag(Page.connect)

            tabContainer {
                SettingsView()
            }
            .tabItem {
                Label("Settings", systemImage: "gearshape.fill")
            }
            .tag(Page.settings)
        }
    }

    private func tabContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        NavigationStack {
            content()
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        if radioManager.isConnected {
                            GlobalStatusToolbar()
                                .environmentObject(radioManager)
                        }
                    }
                }
        }
    }
}

#Preview {
    MainTabView()
        .environmentObject(RadioManager())
}
