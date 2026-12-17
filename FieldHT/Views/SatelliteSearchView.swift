import SwiftUI

struct SatelliteSearchView: View {
    @ObservedObject var vm: SatelliteTrackingViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var searchText = ""

    private var trimmed: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // Refresh an open browser at pass boundaries even when tracking is idle.
    private var passBoundaries: [Date] {
        let rows = vm.nowSoonSatellites + vm.catalogFavorites + vm.searchResults
        let times = rows.flatMap { row in
            (row.passes ?? []).flatMap { [$0.startUTC, $0.endUTC] }
        }
        return Set(times).sorted().map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }

    var body: some View {
        let now = Date()
        TimelineView(.explicit([now] + passBoundaries.filter { $0 > now })) { context in
            satelliteList(now: max(context.date, now))
        }
    }

    private func satelliteList(now: Date) -> some View {
        List {
            if vm.isTracking {
                Label("Choosing another satellite stops tracking.", systemImage: "info.circle")
                    .font(.subheadline)
                    .listRowBackground(Color.clear)
            }
            if trimmed.isEmpty {
                browseSections(now: now)
            } else {
                resultSections(now: now)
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
            prompt: dynamicTypeSize.isAccessibilitySize ? "Name or ID" : "Name, callsign, or NORAD ID"
        )
        .onChange(of: searchText, initial: true) { vm.updateSearch(searchText) }
        .task { vm.warmSatelliteSearchIndex() }
        .onDisappear { vm.updateSearch("") }
    }

    @ViewBuilder
    private func browseSections(now: Date) -> some View {
        let upcoming = Array(vm.nowSoonSatellites.lazy.filter {
            passDetail(for: $0, now: now) != nil
        }.prefix(6))
        let shown = Set(upcoming.map(\.id))
        let favorites = vm.catalogFavorites.filter { !shown.contains($0.id) }
        if !upcoming.isEmpty {
            Section("Visible or Upcoming") {
                ForEach(upcoming) { browserRow(for: $0, now: now) }
            }
        }
        if !favorites.isEmpty {
            Section(upcoming.isEmpty ? "Favorites" : "Other Favorites") {
                ForEach(favorites) { browserRow(for: $0, now: now) }
            }
        }
        if upcoming.isEmpty && favorites.isEmpty {
            ContentUnavailableView(
                "Find a Satellite", systemImage: "globe.americas",
                description: Text("Search by name, callsign, or NORAD ID to preview its frequencies and passes.")
            )
            .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder
    private func resultSections(now: Date) -> some View {
        if !vm.searchResults.isEmpty {
            Section("Results") {
                ForEach(vm.searchResults) { browserRow(for: $0, now: now) }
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

    private func browserRow(for satellite: SatelliteTrackingViewModel.SatelliteRow, now: Date) -> some View {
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
                    if let detail = passDetail(for: satellite, now: now) {
                        Text(detail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Text("NORAD \(String(satellite.id))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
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

    private func passDetail(for satellite: SatelliteTrackingViewModel.SatelliteRow, now: Date) -> String? {
        guard vm.isLocationAuthorized, vm.observerLocation != nil else { return nil }
        if let pass = satellite.passes?.first(where: { Double($0.endUTC) > now.timeIntervalSince1970 }) {
            let peak = "peak \(Int(pass.maxEl.rounded()))°"
            let start = Date(timeIntervalSince1970: TimeInterval(pass.startUTC))
            if start <= now {
                let end = Date(timeIntervalSince1970: TimeInterval(pass.endUTC))
                return "Visible until \(end.formatted(date: .omitted, time: .shortened)) · \(peak)"
            }
            let dateStyle: Date.FormatStyle.DateStyle = Calendar.current.isDateInToday(start) ? .omitted : .abbreviated
            return "Starts \(start.formatted(date: dateStyle, time: .shortened)) · \(peak)"
        }
        if satellite.passes?.isEmpty != false, let elevation = satellite.elevationDeg, elevation.isFinite, elevation > 0 {
            return "Visible at \(Int(elevation.rounded()))° elevation"
        }
        return nil
    }
}
