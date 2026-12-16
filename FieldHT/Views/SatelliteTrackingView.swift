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
    @FocusState private var editingFrequency: String?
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

    private var featuredSatellite: SatelliteTrackingViewModel.SatelliteRow? {
        let now = Int(Date().timeIntervalSince1970)
        return vm.nowSoonSatellites.first { satellite in
            satellite.passes?.contains { $0.endUTC > now } == true
        }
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

    private var footprintRadiusMeters: CLLocationDistance? {
        guard let altitudeKm = vm.selectedAltitudeKm, altitudeKm.isFinite, altitudeKm > 0 else { return nil }
        let earthRadius = 6_371_000.0
        // MapCircle uses surface distance, not the slant distance to the horizon.
        return earthRadius * acos(earthRadius / (earthRadius + altitudeKm * 1_000))
    }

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
                        if selectedCoordinate != nil { orbitPanel }
                    }

                    if hasLocation { missionBrowserPanel }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: vm.selectedSatelliteId) {
                scroll.scrollTo("satellite-tracking-summary", anchor: .top)
            }
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("Satellites")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                if editingFrequency != nil {
                    Spacer()
                    Button("Done") { editingFrequency = nil }
                }
            }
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
        .sensoryFeedback(.selection, trigger: vm.isTracking)
    }

    @ViewBuilder
    private var trackingDeck: some View {
        if let id = vm.selectedSatelliteId {
            let name = vm.selectedSatelliteName ?? "NORAD \(id)"
            SatellitePanel(title: name, accessory: {
                favoriteToggle(id: id, name: name)
            }) {
                if let detail = vm.selectedSatelliteDetailText, !detail.isEmpty {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if let error = vm.errorMessage, !error.isEmpty {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.subheadline)
                }
                if hasLocation {
                    passSummary
                } else {
                    locationPrompt
                }
                if vm.isTracking {
                    observation
                }
                if vm.isTracking || hasLocation {
                    Button {
                        if vm.isTracking {
                            vm.stopTracking()
                        } else {
                            pendingRecenterSatId = id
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
                    .controlSize(.large)
                    .tint(vm.isTracking ? .red : .accentColor)
                }
            }
        } else {
            SatellitePanel(title: "Plan a Pass") {
                if let featuredSatellite, hasLocation {
                    Button {
                        vm.selectSatellite(featuredSatellite.id, name: featuredSatellite.name)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(featuredSatellite.name)
                                .font(.headline)
                            Text(shortSummary(for: featuredSatellite))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
                } else {
                    Text("Choose a satellite to preview its frequencies and plan when to listen.")
                        .foregroundStyle(.secondary)
                }
                Button {
                    showingSearch = true
                } label: {
                    Label("Browse Satellites", systemImage: "magnifyingglass")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                if !hasLocation {
                    Button {
                        vm.selectSatellite(25544, name: "ISS")
                    } label: {
                        Label("Preview the ISS", systemImage: "globe.americas")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    Divider()
                    locationPrompt
                }
            }
        }
    }

    private var hasLocation: Bool {
        vm.isLocationAuthorized && vm.observerLocation != nil
    }

    private var locationPrompt: some View {
        HStack(alignment: .top, spacing: 12) {
            if vm.isLocationAuthorized {
                ProgressView()
                Text("Waiting for your location to calculate local passes…")
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: "location.slash")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Location needed for tracking")
                        .font(.headline)
                    Text("Allow location access to see pass times and antenna bearings.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        Button("Open Location Settings") { openURL(url) }
                            .frame(minHeight: 44)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var passSummary: some View {
        if let pass = vm.selectedPasses.first {
            SatellitePassTimeline(pass: pass)
        } else if vm.isLoadingPasses {
            HStack {
                ProgressView()
                Text("Calculating passes…")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        } else if let message = vm.passStatusMessage, !message.isEmpty {
            Label(message, systemImage: "info.circle")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else if !vm.isTracking {
            Label("No pass time available", systemImage: "clock")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var observation: some View {
        if let azimuth = vm.selectedAzimuth, let elevation = vm.selectedElevation {
            Divider()
            Label(elevation >= 0 ? "Above the horizon" : "Below the horizon",
                  systemImage: elevation >= 0 ? "arrow.up.right" : "arrow.down.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(elevation >= 0 ? Color.accentColor : Color.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 240 : 128))],
                      alignment: .leading, spacing: 12) {
                metric(title: "Azimuth", value: String(format: "%.0f°", azimuth))
                metric(title: "Elevation", value: String(format: "%.0f°", elevation))
                if let range = vm.selectedRangeKm {
                    metric(title: "Range", value: String(format: "%.0f km", range))
                }
                if !vm.isLoadingFrequencies, selectedPlan?.rxMHz != nil, let shift = vm.dopplerRxShiftHz {
                    metric(title: "RX Doppler", value: String(format: "%+d Hz", shift))
                }
            }
            if vm.trackingSource == .offlineStaleTLE {
                Label("Orbit data may be out of date.", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
            } else {
                Text("Using cached orbit data.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } else if hasLocation {
            Label("Waiting for orbit data. Bearings and Doppler corrections are unavailable.",
                  systemImage: "clock")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func metric(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title2.monospacedDigit().weight(.semibold))
                .contentTransition(.numericText())
        }
        .accessibilityElement(children: .combine)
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

    private var selectedPlan: SatFrequencyOption? {
        vm.selectableFrequencyOptions.first { $0.id == vm.selectedFrequencyOptionId }
    }

    private var radioPlanPanel: some View {
        SatellitePanel(title: "Frequencies", accessory: {
            if vm.isLoadingFrequencies {
                ProgressView().accessibilityLabel("Loading frequency plans")
            } else {
                Button("Choose Plan") { showingFrequencyPlans = true }
                    .frame(minHeight: 44)
            }
        }) {
            if vm.isLoadingFrequencies {
                Text("Loading frequency plans…")
                    .foregroundStyle(.secondary)
            } else {
                if let message = vm.frequencyErrorMessage, !message.isEmpty {
                    Label(message, systemImage: "exclamationmark.circle")
                        .font(.subheadline)
                }
                if vm.selectedFrequencyOptionId == "custom" {
                    customFrequencyField(title: "RX", value: $vm.nominalRxMHz)
                    customFrequencyField(title: "TX", value: $vm.nominalTxMHz)
                } else if let plan = selectedPlan {
                    Text(plan.title)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                if vm.selectedFrequencyOptionId != "custom" || vm.isTracking {
                    if selectedPlan?.rxMHz == nil {
                        Text("No downlink listed")
                            .foregroundStyle(.secondary)
                    } else {
                        frequencyRow(isReceive: true, nominal: vm.nominalRxMHz, live: vm.dopplerRxMHz)
                    }
                    Divider()
                    if selectedPlan?.txMHz == nil {
                        Text("No uplink listed")
                            .foregroundStyle(.secondary)
                    } else {
                        frequencyRow(isReceive: false, nominal: vm.nominalTxMHz, live: vm.dopplerTxMHz)
                    }
                }
            }
            Divider()
            radioControls
        }
        .sheet(isPresented: $showingFrequencyPlans) {
            NavigationStack {
                List(vm.selectableFrequencyOptions) { option in
                    Button {
                        vm.selectedFrequencyOptionId = option.id
                        showingFrequencyPlans = false
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(option.title)
                                    .foregroundStyle(.primary)
                                if option.isCustom {
                                    Text("Enter RX and TX frequencies in MHz.")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                } else {
                                    VStack(alignment: .leading, spacing: 2) {
                                        if let rx = option.rxMHz {
                                            Text(String(format: "RX  %.5f MHz", rx))
                                        } else {
                                            Text("No downlink listed")
                                        }
                                        if let tx = option.txMHz {
                                            Text(String(format: "TX  %.5f MHz", tx))
                                        } else {
                                            Text("No uplink listed")
                                        }
                                    }
                                    .foregroundStyle(.secondary)
                                    .font(.subheadline.monospacedDigit())
                                }
                            }
                            Spacer(minLength: 0)
                            if vm.selectedFrequencyOptionId == option.id {
                                Image(systemName: "checkmark")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(.tint)
                            }
                        }
                        .multilineTextAlignment(.leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(vm.selectedFrequencyOptionId == option.id ? .isSelected : [])
                }
                .navigationTitle("Frequency Plans")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showingFrequencyPlans = false }
                    }
                }
            }
        }
    }

    private func frequencyRow(isReceive: Bool, nominal: Double, live: Double?) -> some View {
        let label = Label(isReceive ? "Downlink (RX)" : "Uplink (TX)",
                          systemImage: isReceive ? "arrow.down.left" : "arrow.up.right")
            .font(.subheadline.weight(.medium))
            .foregroundStyle(isReceive ? Color.accentColor : Color.primary)
        let number = Text(String(format: "%.5f MHz", live ?? nominal))
            .font(.headline.monospacedDigit())
            .contentTransition(.numericText())

        return VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    label.fixedSize()
                    Spacer(minLength: 8)
                    number.fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    label
                    number
                }
            }
            if let live {
                Text(String(format: "Nominal %.5f MHz  ·  %+.0f Hz", nominal, (live - nominal) * 1_000_000))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var radioControls: some View {
        autoRetuneToggle
        if let status = radioStatus {
            Label(status, systemImage: "antenna.radiowaves.left.and.right")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if radioManager.isConnected, vm.isTracking {
            Button {
                let channel: ChannelType = radioManager.activeChannel == .off ? .a : radioManager.activeChannel
                vm.applyDopplerToRadio(channel, radioManager: radioManager)
            } label: {
                Text("Apply Frequencies to Radio")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(!vm.canApplyFrequencyPlan || vm.dopplerRxMHz == nil || vm.dopplerTxMHz == nil
                      || radioManager.isBusy || radioManager.isTransmitting)
        }

        DisclosureGroup("Retune Settings", isExpanded: $showingRetuneOptions) {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Retune Threshold", selection: $vm.autoApplyMinDeltaHz) {
                    Text("Any Change").tag(0.0)
                    Text("500 Hz").tag(500.0)
                    Text("1 kHz").tag(1_000.0)
                    Text("2 kHz").tag(2_000.0)
                }
                Toggle("Hold While Receiving", isOn: $vm.holdRetuningWhileReceiving)
            }
            .padding(.top, 8)
        }
    }

    private var autoRetuneToggle: some View {
        Toggle("Automatically Retune Radio", isOn: Binding(
            get: { vm.autoApplyEnabled },
            set: { vm.setAutoApplyEnabled($0, radioManager: radioManager) }
        ))
        .disabled(!vm.canApplyFrequencyPlan && !vm.autoApplyEnabled)
        .accessibilityHint("Applies Doppler corrections while tracking with a connected radio.")
    }

    private var radioStatus: String? {
        if vm.isLoadingFrequencies { return nil }
        if !vm.canApplyFrequencyPlan {
            return vm.selectedFrequencyOptionId == "custom"
                ? "Enter valid RX and TX frequencies to retune."
                : "To retune, choose a complete plan or enter both frequencies in Custom."
        }
        if !radioManager.isConnected {
            return vm.autoApplyEnabled
                ? "Automatic retuning will resume when connected and tracking."
                : "Connect a radio to apply Doppler corrections."
        }
        if !vm.isTracking { return "Start tracking to apply Doppler corrections." }
        if radioManager.isTransmitting { return "Retuning paused while transmitting." }
        if vm.autoApplyEnabled && vm.holdRetuningWhileReceiving && radioManager.isReceiving {
            return "Automatic retuning paused while receiving."
        }
        return nil
    }

    private func customFrequencyField(title: String, value: Binding<Double>) -> some View {
        LabeledContent("\(title) (MHz)") {
            TextField("MHz", value: value, format: .number.precision(.fractionLength(0...5)))
                .keyboardType(.decimalPad)
                .focused($editingFrequency, equals: title)
                .multilineTextAlignment(.trailing)
                .textFieldStyle(.roundedBorder)
                .font(.body.monospacedDigit())
                .accessibilityLabel("\(title) frequency in MHz")
        }
    }

    private var missionBrowserPanel: some View {
        SatellitePanel(title: "Passes and Favorites") {
            Picker("Show satellites", selection: $libraryShelf) {
                ForEach(LibraryShelf.allCases) { shelf in
                    Text(shelf.title).tag(shelf)
                }
            }
            .pickerStyle(.segmented)

            if libraryShelf == .visible {
                LabeledContent("Minimum elevation", value: "\(Int(vm.minElevationDeg.rounded()))°")
                    .font(.subheadline)
                Slider(value: $vm.minElevationDeg, in: 0...30, step: 1)
                    .accessibilityLabel("Minimum elevation")
                    .accessibilityValue("\(Int(vm.minElevationDeg.rounded())) degrees")
            }

            if vm.isLoading || vm.isLoadingPasses {
                HStack {
                    ProgressView()
                    Text("Updating passes…")
                        .foregroundStyle(.secondary)
                }
            } else if visibleRows.isEmpty {
                Text(libraryShelf.emptyTitle)
                    .font(.headline)
                Text(libraryShelf.emptyMessage)
                    .foregroundStyle(.secondary)
                HStack {
                    if libraryShelf != .favorites {
                        Button("Refresh") { vm.refreshAbove() }
                    }
                    Button("Browse Satellites") { showingSearch = true }
                }
                .buttonStyle(.bordered)
            }

            ForEach(visibleRows) { sat in
                Divider()
                satelliteRow(for: sat)
            }
        }
    }

    private func satelliteRow(for sat: SatelliteTrackingViewModel.SatelliteRow) -> some View {
        let selected = vm.selectedSatelliteId == sat.id
        return HStack(spacing: 12) {
            Button {
                if !selected { vm.selectSatellite(sat.id, name: sat.name) }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(sat.name)
                            .font(.headline)
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.tint)
                        }
                    }
                    Text(shortSummary(for: sat))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("NORAD \(sat.id)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])

            favoriteToggle(id: sat.id, name: sat.name)
        }
    }

    @ViewBuilder
    private func favoriteToggle(id: Int, name: String) -> some View {
        let favorite = vm.favoriteSatelliteIds.contains(id)
        if favorite && id == 25544 {
            Image(systemName: "star.fill")
                .foregroundStyle(.orange)
                .accessibilityLabel("Always in Favorites")
        } else {
            Button {
                if favorite {
                    vm.removeFavorite(id)
                } else {
                    vm.addFavorite(id, name: name)
                }
            } label: {
                Image(systemName: favorite ? "star.fill" : "star")
                    .font(.headline)
                    .foregroundStyle(favorite ? Color.orange : Color.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(favorite ? "Remove \(name) from Favorites" : "Add \(name) to Favorites")
        }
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

private struct SatellitePassTimeline: View {
    let pass: SatelliteTrackingViewModel.Pass

    private var start: Date { Date(timeIntervalSince1970: TimeInterval(pass.startUTC)) }
    private var peak: Date { Date(timeIntervalSince1970: TimeInterval(pass.maxUTC)) }
    private var end: Date { Date(timeIntervalSince1970: TimeInterval(pass.endUTC)) }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            if context.date < end {
                let active = context.date >= start
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Label(active ? "In range now" : "Next pass",
                              systemImage: active ? "dot.radiowaves.left.and.right" : "clock")
                            .font(.headline)
                        Spacer()
                        Text(start, format: .dateTime.weekday().month().day())
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(active ? "Ends in" : "Starts in")
                        Text(active ? end : start, style: .timer)
                            .monospacedDigit()
                    }
                    .font(.title3.weight(.semibold))
                    .accessibilityElement(children: .combine)
                    if active {
                        ProgressView(timerInterval: start...end, countsDown: false) {
                            EmptyView()
                        } currentValueLabel: {
                            EmptyView()
                        }
                        .accessibilityLabel("Pass progress")
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            milestone("Start", date: start)
                            Spacer(minLength: 8)
                            milestone("Peak \(Int(pass.maxEl.rounded()))°", date: peak)
                            Spacer(minLength: 8)
                            milestone("End", date: end)
                        }
                        .fixedSize(horizontal: false, vertical: true)

                        VStack(alignment: .leading) {
                            LabeledContent("Start") { Text(start, style: .time) }
                            LabeledContent("Peak \(Int(pass.maxEl.rounded()))°") { Text(peak, style: .time) }
                            LabeledContent("End") { Text(end, style: .time) }
                        }
                    }
                }
            } else {
                Text("Pass ended")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func milestone(_ title: String, date: Date) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(date, style: .time)
                .font(.body.monospacedDigit().weight(.medium))
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

private struct SatellitePanel<Accessory: View, Content: View>: View {
    let title: String
    @ViewBuilder let accessory: Accessory
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    heading
                    Spacer(minLength: 8)
                    accessory
                }
                VStack(alignment: .leading) {
                    heading
                    accessory
                }
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
    }

    private var heading: some View {
        Text(title)
            .font(.title2.bold())
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

private extension SatellitePanel where Accessory == EmptyView {
    init(title: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, accessory: { EmptyView() }, content: content)
    }
}
