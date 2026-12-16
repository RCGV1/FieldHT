import SwiftUI
import MapKit

struct SatelliteTrackingView: View {
    @EnvironmentObject private var radioManager: RadioManager
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL
    @StateObject private var vm = SatelliteTrackingViewModel()

    @State private var mapCamera: MapCameraPosition = .automatic
    @State private var pendingRecenterSatId: Int?
    @State private var isMapExpanded = false
    @State private var showingSearch = false
    @State private var showingFrequencyPlans = false
    @State private var showingRetuneOptions = false
    @State private var libraryShelf: LibraryShelf = .ready

    private enum LibraryShelf: String, CaseIterable, Identifiable {
        case ready
        case favorites
        case visible

        var id: String { rawValue }

        var title: String {
            switch self {
            case .ready: return "Upcoming"
            case .favorites: return "Favorites"
            case .visible: return "Visible"
            }
        }

        var emptyTitle: String {
            switch self {
            case .ready: return "No upcoming passes"
            case .favorites: return "No favorites yet"
            case .visible: return "Nothing above your cutoff"
            }
        }

        var emptyMessage: String {
            switch self {
            case .ready:
                return "Upcoming and active passes appear here."
            case .favorites:
                return "Browse the catalog to add a satellite to Favorites."
            case .visible:
                return "Lower the elevation filter or refresh after a location fix."
            }
        }
    }

    private enum StatusStyle {
        case idle
        case upcoming
        case live

        var symbol: String {
            switch self {
            case .idle: return "satellite"
            case .upcoming: return "clock.badge"
            case .live: return "dot.radiowaves.left.and.right"
            }
        }

        var tint: Color {
            switch self {
            case .idle: return Color(red: 0.31, green: 0.72, blue: 0.92)
            case .upcoming: return Color(red: 0.96, green: 0.68, blue: 0.20)
            case .live: return Color(red: 0.38, green: 0.95, blue: 0.63)
            }
        }
    }

    private var selectedCoordinate: CLLocationCoordinate2D? {
        guard let first = vm.selectedPositions.first else { return nil }
        return CLLocationCoordinate2D(latitude: first.latDeg, longitude: first.lonDeg)
    }

    private var pathPositions: [OfflineSatPosition] {
        if vm.selectedPathPositions.count >= 2 {
            return vm.selectedPathPositions
        }
        return vm.selectedPositions
    }

    private var pathCoordinates: [CLLocationCoordinate2D] {
        pathPositions.map { CLLocationCoordinate2D(latitude: $0.latDeg, longitude: $0.lonDeg) }
    }

    private var pathPolylineNear: [CLLocationCoordinate2D] {
        let coords = pathCoordinates
        guard coords.count >= 2 else { return [] }
        let splitIndex = max(2, min(coords.count - 1, coords.count / 4))
        return Array(coords.prefix(splitIndex))
    }

    private var pathPolylineFuture: [CLLocationCoordinate2D] {
        let coords = pathCoordinates
        guard coords.count >= 2 else { return [] }
        let splitIndex = max(2, min(coords.count - 1, coords.count / 4))
        return Array(coords[(splitIndex - 1)...])
    }

    private var pathLastCoordinate: CLLocationCoordinate2D? {
        pathCoordinates.last
    }

    private var selectedSatelliteRow: SatelliteTrackingViewModel.SatelliteRow? {
        guard let satId = vm.selectedSatelliteId else { return nil }
        let pools = [
            vm.favoriteSatellites,
            vm.nowSoonSatellites,
            vm.discoverSatellites
        ]

        for pool in pools {
            if let row = pool.first(where: { $0.id == satId }) {
                return row
            }
        }

        return nil
    }

    private var featuredSatellite: SatelliteTrackingViewModel.SatelliteRow? {
        let now = Int(Date().timeIntervalSince1970)
        return vm.nowSoonSatellites.first { satellite in
            satellite.passes?.contains { $0.endUTC > now } == true
        }
    }

    private var selectedPass: SatelliteTrackingViewModel.Pass? {
        let now = Int(Date().timeIntervalSince1970)
        return selectedSatelliteRow?.passes?.first { $0.endUTC > now }
    }

    private var visibleRows: [SatelliteTrackingViewModel.SatelliteRow] {
        switch libraryShelf {
        case .ready:
            return Array(vm.nowSoonSatellites.prefix(10))
        case .favorites:
            return vm.favoriteSatellites
        case .visible:
            return Array(vm.discoverSatellites.prefix(16))
        }
    }

    private var missionStatus: (title: String, subtitle: String, style: StatusStyle) {
        guard vm.selectedSatelliteId != nil else {
            return ("Pick a satellite", "Start with a pass that is live now or browse the catalog.", .idle)
        }

        if vm.isTracking {
            if let el = vm.selectedElevation, el > 0 {
                return ("Above horizon", vm.trackingCountdownText() ?? "Tracking pass", .live)
            }
            return ("Tracking", vm.trackingCountdownText() ?? "Waiting for a position update", .upcoming)
        }

        if let countdown = vm.trackingCountdownText() {
            return ("Upcoming pass", countdown, .upcoming)
        }

        return ("Selected", "Start tracking to see live position and Doppler estimates.", .idle)
    }

    private var footprintRadiusMeters: CLLocationDistance? {
        guard let altitudeKm = vm.selectedAltitudeKm, altitudeKm.isFinite, altitudeKm > 0 else { return nil }
        let earthRadius = 6_371_000.0
        // MapCircle uses surface distance, not the slant distance to the horizon.
        return earthRadius * acos(earthRadius / (earthRadius + altitudeKm * 1_000))
    }

    private let panelStroke = Color.primary.opacity(0.08)
    private let primaryText = Color.primary
    private let secondaryText = Color.secondary
    private let accentOrange = Color.orange
    private let accentCyan = Color.accentColor

    private var mapContent: some View {
        Map(position: $mapCamera) {
            UserAnnotation()

            if let coord = selectedCoordinate {
                Annotation(vm.selectedSatelliteName ?? "Satellite", coordinate: coord) {
                    VStack(spacing: 6) {
                        Circle()
                            .fill(accentOrange)
                            .frame(width: 12, height: 12)
                            .overlay {
                                Circle()
                                    .stroke(accentOrange.opacity(0.35), lineWidth: 10)
                            }

                        Text(vm.selectedSatelliteName ?? "Satellite")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.35), in: Capsule())
                            .foregroundStyle(.white)
                    }
                }

                if let radius = footprintRadiusMeters {
                    MapCircle(center: coord, radius: radius)
                        .foregroundStyle(accentOrange.opacity(0.08))
                        .stroke(accentOrange.opacity(0.28), lineWidth: 1.5)
                }
            }

            if pathPolylineNear.count >= 2 {
                MapPolyline(coordinates: pathPolylineNear)
                    .stroke(accentOrange, lineWidth: 3)
            }

            if pathPolylineFuture.count >= 2 {
                MapPolyline(coordinates: pathPolylineFuture)
                    .stroke(
                        accentCyan.opacity(0.65),
                        style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round, dash: [10, 8])
                    )
            }

            if let last = pathLastCoordinate, pathPolylineFuture.count >= 2 {
                Annotation("Future", coordinate: last) {
                    Circle()
                        .fill(accentCyan)
                        .frame(width: 9, height: 9)
                }
            }
        }
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 16) {
                    trackingDeck
                        .id("satellite-tracking-summary")

                    if vm.selectedSatelliteId != nil {
                        radioPlanPanel
                        orbitPanel
                    }

                    missionBrowserPanel
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .onChange(of: vm.selectedSatelliteId) {
                scroll.scrollTo("satellite-tracking-summary", anchor: .top)
            }
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("Satellites")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingSearch = true
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .accessibilityLabel("Browse satellites")
            }
        }
        .sheet(isPresented: $showingSearch) {
            NavigationStack {
                SatelliteSearchView(vm: vm)
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $isMapExpanded) {
            NavigationStack {
                mapContent
                    .mapControls {
                        MapUserLocationButton()
                        MapCompass()
                        MapScaleView()
                        MapPitchToggle()
                    }
                    .navigationTitle(vm.selectedSatelliteName ?? "Orbit")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { isMapExpanded = false }
                        }
                    }
            }
        }
        .refreshable {
            vm.refreshAbove()
        }
        .onAppear {
            vm.requestLocationIfNeeded()
        }
        .onDisappear {
            vm.stop()
        }
        .onChange(of: vm.selectedPositions) {
            if let satId = vm.selectedSatelliteId,
               pendingRecenterSatId == satId,
               let coord = selectedCoordinate {
                let span = MKCoordinateSpan(latitudeDelta: 30, longitudeDelta: 30)
                mapCamera = .region(MKCoordinateRegion(center: coord, span: span))
                pendingRecenterSatId = nil
            }
        }
        .onChange(of: vm.selectedSatelliteId) {
            pendingRecenterSatId = vm.selectedSatelliteId
            vm.onSelectionChanged(radioManager: radioManager)
        }
        .onChange(of: vm.dopplerRxMHz) {
            vm.onDopplerUpdated(radioManager: radioManager)
        }
        .onChange(of: vm.dopplerTxMHz) { vm.onDopplerUpdated(radioManager: radioManager) }
        .onChange(of: radioManager.isReceiving) {
            if !radioManager.isReceiving { vm.onDopplerUpdated(radioManager: radioManager) }
        }
        .onChange(of: radioManager.isTransmitting) {
            if !radioManager.isTransmitting { vm.onDopplerUpdated(radioManager: radioManager) }
        }
        .onChange(of: radioManager.isConnected) {
            vm.resetRadioRetuning()
            if radioManager.isConnected, vm.isTracking { vm.onSelectionChanged(radioManager: radioManager) }
        }
        .onChange(of: vm.autoApplyMinDeltaHz) { vm.onDopplerUpdated(radioManager: radioManager) }
        .onChange(of: vm.holdRetuningWhileReceiving) { vm.onDopplerUpdated(radioManager: radioManager) }
        .onChange(of: vm.selectedFrequencyOptionId) {
            vm.onFrequencyOptionChanged(radioManager: radioManager)
        }
        .onChange(of: vm.nominalRxMHz) {
            vm.scheduleFreqModeParameterSync(radioManager: radioManager)
        }
        .onChange(of: vm.nominalTxMHz) {
            vm.scheduleFreqModeParameterSync(radioManager: radioManager)
        }
        .sensoryFeedback(.selection, trigger: vm.selectedSatelliteId)
        .sensoryFeedback(.success, trigger: vm.isTracking)
    }

    private var trackingDeck: some View {
        SatellitePanel(
            title: vm.selectedSatelliteName ?? "Pass Planner",
            subtitle: vm.selectedSatelliteId == nil ? nil : selectedSubtitleText,
            accessory: {
                if vm.selectedSatelliteId != nil {
                    statusBadge(
                        title: missionStatus.title,
                        symbol: missionStatus.style.symbol,
                        tint: missionStatus.style.tint
                    )
                }
            }
        ) {
            VStack(alignment: .leading, spacing: 14) {
                if let banner = statusBannerText {
                    infoStrip(title: banner.title, detail: banner.detail, symbol: banner.symbol, tint: banner.tint)
                    if !vm.isLocationAuthorized, let url = URL(string: UIApplication.openSettingsURLString) {
                        Button("Location Settings") { openURL(url) }
                            .buttonStyle(.bordered)
                    }
                }

                if vm.selectedSatelliteId == nil {
                    if let featuredSatellite {
                        Button {
                            vm.selectSatellite(featuredSatellite.id, name: featuredSatellite.name)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Label("Preview \(featuredSatellite.name)", systemImage: "scope")
                                    .font(.headline)
                                Text(shortSummary(for: featuredSatellite))
                                    .font(.subheadline)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.bordered)
                    }

                    Button {
                        showingSearch = true
                    } label: {
                        Label("Browse Satellites", systemImage: "magnifyingglass")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button {
                        if vm.isTracking {
                            vm.stopTracking()
                        } else {
                            vm.startTrackingSelected()
                        }
                    } label: {
                        Label(
                            vm.isTracking ? "Stop Tracking" : "Start Tracking",
                            systemImage: vm.isTracking ? "stop.fill" : "play.fill"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(vm.isTracking ? .red : .accentColor)
                    .disabled(!vm.isTracking && vm.observerLocation == nil)
                    if let passCardText = selectedPassCardText {
                        infoStrip(
                            title: passCardText.title,
                            detail: passCardText.detail,
                            symbol: passCardText.symbol,
                            tint: passCardText.tint
                        )
                    }

                    metricsGrid

                    if let source = vm.trackingSourceText() {
                        Text(source)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var orbitPanel: some View {
        SatellitePanel(title: "Orbit and Footprint") {
            Button {
                isMapExpanded = true
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    mapContent
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .frame(height: 180)
                        .clipShape(.rect(cornerRadius: 12))

                    Label("Expand Map", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.caption.weight(.semibold))
                        .padding(8)
                        .background(.regularMaterial, in: Capsule())
                        .padding(8)
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var radioPlanPanel: some View {
        SatellitePanel(
            title: "Frequencies",
            subtitle: radioManager.isConnected ? nil : "Connect a radio to apply Doppler corrections."
        ) {
            VStack(alignment: .leading, spacing: 14) {
                Button {
                    showingFrequencyPlans = true
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Frequency Plan")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(secondaryText)

                            Text(selectedFrequencyPlanTitle)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(primaryText)
                                .multilineTextAlignment(.leading)
                                .lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 8)

                        if vm.isLoadingFrequencies {
                            ProgressView()
                                .tint(accentOrange)
                        } else {
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.footnote.weight(.bold))
                                .foregroundStyle(secondaryText)
                                .padding(.top, 4)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(.plain)
                .sheet(isPresented: $showingFrequencyPlans) {
                    NavigationStack {
                        List {
                            ForEach(vm.selectableFrequencyOptions) { option in
                                Button {
                                    vm.selectedFrequencyOptionId = option.id
                                    showingFrequencyPlans = false
                                } label: {
                                    HStack(alignment: .top, spacing: 12) {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(option.title)
                                                .foregroundStyle(.primary)
                                            if let rx = option.rxMHz, let tx = option.txMHz {
                                                Text(String(format: "RX %.5f  TX %.5f", rx, tx))
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            } else if let rx = option.rxMHz {
                                                Text(String(format: "RX %.5f", rx))
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            } else if let tx = option.txMHz {
                                                Text(String(format: "TX %.5f", tx))
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer()
                                        if vm.selectedFrequencyOptionId == option.id {
                                            Image(systemName: "checkmark")
                                                .foregroundStyle(accentOrange)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .navigationTitle("Frequency Plans")
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Done") {
                                    showingFrequencyPlans = false
                                }
                            }
                        }
                    }
                }

                ViewThatFits {
                    HStack(spacing: 12) {
                        frequencyMetric(title: "Downlink (RX)", nominal: vm.nominalRxMHz, live: vm.dopplerRxMHz, tint: accentCyan)
                        frequencyMetric(title: "Uplink (TX)", nominal: vm.nominalTxMHz, live: vm.dopplerTxMHz, tint: accentOrange)
                    }

                    VStack(spacing: 12) {
                        frequencyMetric(title: "Downlink (RX)", nominal: vm.nominalRxMHz, live: vm.dopplerRxMHz, tint: accentCyan)
                        frequencyMetric(title: "Uplink (TX)", nominal: vm.nominalTxMHz, live: vm.dopplerTxMHz, tint: accentOrange)
                    }
                }

                if vm.selectedFrequencyOptionId == "custom" {
                    ViewThatFits {
                        HStack(spacing: 12) {
                            customFrequencyField(title: "RX", value: $vm.nominalRxMHz)
                            customFrequencyField(title: "TX", value: $vm.nominalTxMHz)
                        }

                        VStack(spacing: 12) {
                            customFrequencyField(title: "RX", value: $vm.nominalRxMHz)
                            customFrequencyField(title: "TX", value: $vm.nominalTxMHz)
                        }
                    }
                }

                Toggle("Automatically Retune Radio", isOn: Binding(
                    get: { vm.autoApplyEnabled },
                    set: { vm.setAutoApplyEnabled($0, radioManager: radioManager) }
                ))
                .accessibilityHint("Applies Doppler corrections while tracking with a connected radio.")

                Button("Apply Frequencies to Radio", systemImage: "antenna.radiowaves.left.and.right") {
                    let channel: ChannelType = radioManager.activeChannel == .off ? .a : radioManager.activeChannel
                    vm.applyDopplerToRadio(channel, radioManager: radioManager)
                }
                .buttonStyle(.bordered)
                .disabled(!radioManager.isConnected || !vm.isTracking || vm.dopplerRxMHz == nil
                          || radioManager.isBusy || radioManager.isTransmitting)

                DisclosureGroup("Retune Settings", isExpanded: $showingRetuneOptions) {
                    Picker("Retune Threshold", selection: $vm.autoApplyMinDeltaHz) {
                        Text("Any Change").tag(0.0)
                        Text("500 Hz").tag(500.0)
                        Text("1 kHz").tag(1_000.0)
                        Text("2 kHz").tag(2_000.0)
                    }
                    Toggle("Hold While Receiving", isOn: $vm.holdRetuningWhileReceiving)
                }

                if let message = vm.frequencyErrorMessage, !message.isEmpty {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(secondaryText)
                }

                if vm.hasMoreFrequencyOptions {
                    Button {
                        withAnimation(.snappy(duration: 0.28)) {
                            vm.showAllFrequencyOptions.toggle()
                        }
                    } label: {
                        Label(
                            vm.showAllFrequencyOptions ? "Show fewer plans" : "Show more plans",
                            systemImage: vm.showAllFrequencyOptions ? "chevron.up" : "chevron.down"
                        )
                        .font(.footnote.weight(.semibold))
                    }
                    .tint(primaryText)
                }
            }
        }
    }

    private var missionBrowserPanel: some View {
        SatellitePanel(
            title: "Passes and Favorites"
        ) {
            VStack(alignment: .leading, spacing: 16) {
                Picker("Satellite shelf", selection: $libraryShelf) {
                    ForEach(LibraryShelf.allCases) { shelf in
                        Text(shelf.title).tag(shelf)
                    }
                }
                .pickerStyle(.segmented)

                if libraryShelf == .visible {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Minimum elevation")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(secondaryText)
                            Spacer()
                            Text("\(Int(vm.minElevationDeg.rounded()))°")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(primaryText)
                        }

                        Slider(value: $vm.minElevationDeg, in: 0...30, step: 1)
                            .tint(accentOrange)
                    }
                    .padding(14)
                    .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }

                if vm.isLoading {
                    HStack(spacing: 10) {
                        ProgressView()
                            .tint(accentOrange)
                        Text("Refreshing visible passes…")
                            .font(.footnote)
                            .foregroundStyle(secondaryText)
                    }
                }

                if visibleRows.isEmpty {
                    if !vm.isLoading && !vm.isLoadingPasses {
                        emptyShelfView(for: libraryShelf)
                    }
                } else {
                    VStack(spacing: 10) {
                        ForEach(visibleRows) { sat in
                            satelliteRow(for: sat)
                        }
                    }
                }
            }
        }
    }

    private var metricsGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2), spacing: 12) {
            metricTile(
                title: "Azimuth",
                value: vm.selectedAzimuth.map { String(format: "%.0f°", $0) } ?? "—",
                detail: "Bearing"
            )
            metricTile(
                title: "Elevation",
                value: vm.selectedElevation.map { String(format: "%.0f°", $0) } ?? "—",
                detail: "Look angle"
            )
            metricTile(
                title: "Range",
                value: vm.selectedRangeKm.map { String(format: "%.0f km", $0) } ?? "—",
                detail: "Slant distance"
            )
            metricTile(
                title: "Doppler",
                value: vm.dopplerRxShiftHz.map { String(format: "%+d Hz", $0) } ?? "—",
                detail: "RX shift"
            )
        }
    }

    private var selectedSubtitleText: String {
        let detail = vm.selectedSatelliteDetailText?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let detail, !detail.isEmpty {
            return detail
        }
        return missionStatus.subtitle
    }

    private var selectedFrequencyPlanTitle: String {
        vm.frequencyOptions.first(where: { $0.id == vm.selectedFrequencyOptionId })?.title ?? "Custom"
    }

    private var selectedPassCardText: (title: String, detail: String, symbol: String, tint: Color)? {
        guard let pass = selectedPass else { return nil }

        let nowUnix = Int(Date().timeIntervalSince1970)
        let maxEl = Int(pass.maxEl.rounded())
        let durationMinutes = max(1, (pass.endUTC - pass.startUTC) / 60)
        let maxText = timeText(pass.maxUTC)

        if pass.startUTC <= nowUnix && pass.endUTC >= nowUnix {
            return (
                title: "In range now",
                detail: "Peaks at \(maxText) • max \(maxEl)° • about \(durationMinutes) min total",
                symbol: "dot.radiowaves.left.and.right",
                tint: Color(red: 0.38, green: 0.95, blue: 0.63)
            )
        }

        return (
            title: "Next pass",
            detail: "\(dateTimeText(pass.startUTC)) • max \(maxEl)° • around \(durationMinutes) min",
            symbol: "clock.arrow.circlepath",
            tint: accentOrange
        )
    }

    private var statusBannerText: (title: String, detail: String, symbol: String, tint: Color)? {
        if let error = vm.errorMessage, !error.isEmpty {
            return ("Satellite Status", error, "exclamationmark.circle", .orange)
        }

        if !vm.isLocationAuthorized {
            return ("Location Needed", "Allow location access to calculate local passes and antenna bearings.", "location.slash", .orange)
        }

        if vm.observerLocation == nil {
            return ("Waiting for Location", "Passes will appear after a location fix.", "location", .accentColor)
        }

        if let msg = vm.passStatusMessage, !msg.isEmpty {
            return (
                title: "Pass status",
                detail: msg,
                symbol: "info.circle",
                tint: accentCyan
            )
        }

        if vm.isLoadingPasses {
            return (
                title: "Computing passes",
                detail: "Building the next useful windows from your current location.",
                symbol: "clock.arrow.trianglehead.counterclockwise.rotate.90",
                tint: accentCyan
            )
        }

        return nil
    }

    @ViewBuilder
    private func emptyShelfView(for shelf: LibraryShelf) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(shelf.emptyTitle)
                .font(.headline)
                .foregroundStyle(primaryText)
            Text(shelf.emptyMessage)
                .font(.subheadline)
                .foregroundStyle(secondaryText)

            HStack(spacing: 10) {
                Button {
                    if shelf == .favorites {
                        showingSearch = true
                    } else {
                        vm.refreshAbove()
                    }
                } label: {
                    Label(
                        shelf == .favorites ? "Browse satellites" : "Refresh queue",
                        systemImage: shelf == .favorites ? "magnifyingglass" : "arrow.clockwise"
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(accentOrange)

                if shelf != .favorites {
                    Button("Browse") {
                        showingSearch = true
                    }
                    .buttonStyle(.bordered)
                    .tint(.accentColor)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func satelliteRow(for sat: SatelliteTrackingViewModel.SatelliteRow) -> some View {
        HStack(spacing: 12) {
            Button {
                if vm.selectedSatelliteId != sat.id {
                    vm.stopTracking()
                    vm.selectSatellite(sat.id, name: sat.name)
                }
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(sat.name)
                                .font(.headline.weight(.semibold))
                                .foregroundStyle(primaryText)
                                .lineLimit(1)

                            if vm.selectedSatelliteId == sat.id {
                                Image(systemName: vm.isTracking ? "dot.radiowaves.left.and.right" : "checkmark.circle.fill")
                                    .foregroundStyle(vm.isTracking ? accentOrange : accentCyan)
                            }
                        }

                        Text(shortSummary(for: sat))
                            .font(.subheadline)
                            .foregroundStyle(secondaryText)
                            .multilineTextAlignment(.leading)

                        Text("NORAD \(sat.id)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            favoriteToggle(for: sat)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(vm.selectedSatelliteId == sat.id ? accentOrange.opacity(0.18) : .primary.opacity(0.05))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(vm.selectedSatelliteId == sat.id ? accentOrange.opacity(0.42) : panelStroke, lineWidth: 1)
        }
    }

    @ViewBuilder
    private func favoriteToggle(for sat: SatelliteTrackingViewModel.SatelliteRow) -> some View {
        let isFavorite = vm.favoriteSatelliteIds.contains(sat.id)

        Button {
            if isFavorite {
                vm.removeFavorite(sat.id)
            } else {
                vm.addFavorite(sat.id, name: sat.name)
            }
        } label: {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .font(.headline.weight(.semibold))
                .foregroundStyle(isFavorite ? accentOrange : secondaryText)
                .frame(width: 38, height: 38)
                .background(.primary.opacity(0.07), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isFavorite ? "Remove \(sat.name) from Favorites" : "Add \(sat.name) to Favorites")
        .accessibilityAddTraits(isFavorite ? .isSelected : [])
        .disabled(isFavorite && sat.id == 25544)
        .opacity(isFavorite && sat.id == 25544 ? 0.75 : 1)
    }

    private func shortSummary(for sat: SatelliteTrackingViewModel.SatelliteRow) -> String {
        let nowUnix = Int(Date().timeIntervalSince1970)

        if let pass = sat.passes?.first(where: { $0.endUTC > nowUnix }) {
            if pass.startUTC <= nowUnix && pass.endUTC >= nowUnix {
                return "In range now • max \(Int(pass.maxEl.rounded()))° • ends \(timeText(pass.endUTC))"
            }

            return "\(dateTimeText(pass.startUTC)) • max \(Int(pass.maxEl.rounded()))°"
        }

        if let elevation = sat.elevationDeg {
            return String(format: "Visible now • elevation %.0f°", elevation)
        }

        return "Pass time unavailable"
    }

    private func timeText(_ unix: Int) -> String {
        SatelliteTrackingView.timeFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(unix)))
    }

    private func dateTimeText(_ unix: Int) -> String {
        SatelliteTrackingView.dateTimeFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(unix)))
    }

    private func statusBadge(title: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.caption.weight(.bold))
            Text(title)
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(tint.opacity(0.24), in: Capsule())
        .overlay {
            Capsule()
                .stroke(tint.opacity(0.55), lineWidth: 1)
        }
    }

    private func infoStrip(title: String, detail: String, symbol: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.headline.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(primaryText)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func metricTile(title: String, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.caption2.weight(.bold))
                .tracking(0.8)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.bold))
                .foregroundStyle(primaryText)
                .contentTransition(.numericText())
            Text(detail)
                .font(.caption)
                .foregroundStyle(secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func frequencyMetric(title: String, nominal: Double, live: Double?, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Circle()
                    .fill(tint)
                    .frame(width: 8, height: 8)
            }

            Text((live ?? (nominal > 0 ? nominal : nil)).map { String(format: "%.5f MHz", $0) } ?? "—")
                .font(.title3.monospacedDigit().weight(.semibold))
                .minimumScaleFactor(0.75)
                .lineLimit(1)
                .foregroundStyle(primaryText)
                .contentTransition(.numericText())

            if let live, nominal > 0 {
                Text(String(format: "Nominal %.5f MHz", nominal))
                    .font(.caption)
                    .foregroundStyle(secondaryText)
                Text(String(format: "Doppler %+.0f Hz", (live - nominal) * 1_000_000))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(secondaryText)
            } else {
                Text(nominal > 0 ? "Nominal" : "Frequency unavailable")
                    .font(.caption)
                    .foregroundStyle(secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(tint.opacity(0.25), lineWidth: 1)
        }
    }

    private func customFrequencyField(title: String, value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(secondaryText)

            TextField(title, value: value, format: .number.precision(.fractionLength(0...5)))
                .keyboardType(.decimalPad)
                .textFieldStyle(.plain)
                .font(.headline.monospacedDigit())
                .foregroundStyle(primaryText)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}

private struct SatellitePanel<Accessory: View, Content: View>: View {
    let title: String
    let subtitle: String?
    let accessory: Accessory
    let content: Content

    init(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder accessory: () -> Accessory,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    titleBlock
                    Spacer(minLength: 0)
                    accessory
                }

                VStack(alignment: .leading, spacing: 12) {
                    titleBlock
                    accessory
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            content
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.title3.weight(.bold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private extension SatellitePanel where Accessory == EmptyView {
    init(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.init(title: title, subtitle: subtitle, accessory: { EmptyView() }, content: content)
    }
}
