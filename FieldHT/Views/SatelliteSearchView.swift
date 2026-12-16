import SwiftUI

struct SatelliteSearchView: View {
    @ObservedObject var vm: SatelliteTrackingViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    private var trimmed: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var favorites: [SatelliteTrackingViewModel.SatelliteRow] {
        vm.catalogFavorites
    }

    private var upcoming: [SatelliteTrackingViewModel.SatelliteRow] {
        Array(vm.nowSoonSatellites.lazy.filter { !vm.favoriteSatelliteIds.contains($0.id) }.prefix(6))
    }

    var body: some View {
        List {
            if trimmed.isEmpty {
                browseSections
            } else {
                resultSections
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Browse Satellites")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Name, callsign, or NORAD ID"
        )
        .onChange(of: searchText, initial: true) { vm.updateSearch(searchText) }
        .task { vm.warmSatelliteSearchIndex() }
        .onDisappear { vm.updateSearch("") }
    }

    @ViewBuilder
    private var browseSections: some View {
        if !upcoming.isEmpty {
            Section("Visible or Upcoming") {
                ForEach(upcoming) { browserRow(for: $0) }
            }
        }
        if !favorites.isEmpty {
            Section("Favorites") {
                ForEach(favorites) { browserRow(for: $0) }
            }
        }
        if upcoming.isEmpty && favorites.isEmpty {
            ContentUnavailableView(
                "Find a Satellite", systemImage: "satellite.dish",
                description: Text("Search by name, callsign, or NORAD ID to preview its frequencies and passes.")
            )
            .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder
    private var resultSections: some View {
        if !vm.searchResults.isEmpty {
            Section("Results") {
                ForEach(vm.searchResults) { browserRow(for: $0) }
            }
        }

        if vm.isSearching {
            Section {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Searching catalog…")
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        } else if vm.searchUnavailable {
            Section {
                Label("Satellite catalog unavailable", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
                Button("Try Again") { vm.updateSearch(searchText) }
            }
        } else if vm.searchResults.isEmpty {
            if trimmed.count < 2 {
                Text("Enter at least two characters to search the catalog.")
                    .foregroundStyle(.secondary)
            } else {
                ContentUnavailableView.search(text: trimmed)
                    .listRowBackground(Color.clear)
            }
        }
    }

    private func browserRow(for satellite: SatelliteTrackingViewModel.SatelliteRow) -> some View {
        let selected = vm.selectedSatelliteId == satellite.id
        let favorite = vm.favoriteSatelliteIds.contains(satellite.id)
        let lockedFavorite = favorite && satellite.id == 25544
        return HStack(spacing: 8) {
            Button {
                if !selected { vm.selectSatellite(satellite.id, name: satellite.name) }
                dismiss()
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(satellite.name)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text("NORAD \(String(satellite.id))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let detail = passDetail(for: satellite) {
                        Text(detail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
            }
            if lockedFavorite {
                Image(systemName: "star.fill")
                    .foregroundStyle(.orange)
                    .frame(width: 44, height: 44)
                    .accessibilityLabel("In Favorites")
            } else {
                Button {
                    if favorite {
                        vm.removeFavorite(satellite.id)
                    } else {
                        vm.addFavorite(satellite.id, name: satellite.name)
                    }
                } label: {
                    Image(systemName: favorite ? "star.fill" : "star")
                        .foregroundStyle(favorite ? Color.orange : .secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(favorite
                                    ? "Remove \(satellite.name) from Favorites" : "Add \(satellite.name) to Favorites")
            }
        }
        .padding(.vertical, 2)
    }

    private func passDetail(for satellite: SatelliteTrackingViewModel.SatelliteRow) -> String? {
        let now = Date()
        if let pass = satellite.passes?.first(where: { Double($0.endUTC) > now.timeIntervalSince1970 }) {
            let start = Date(timeIntervalSince1970: TimeInterval(pass.startUTC))
            if start <= now {
                let end = Date(timeIntervalSince1970: TimeInterval(pass.endUTC))
                return "Visible until \(end.formatted(date: .omitted, time: .shortened))"
            }
            return "Next pass \(start.formatted(date: .abbreviated, time: .shortened))"
        }
        if let elevation = satellite.elevationDeg, elevation > 0 {
            return "Visible at \(Int(elevation.rounded()))° elevation"
        }
        return nil
    }
}
