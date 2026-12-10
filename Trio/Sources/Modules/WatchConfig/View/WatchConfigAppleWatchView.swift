import SwiftUI
import Swinject

struct WatchConfigAppleWatchView: BaseView {
    static let cornerLabelHint = String(
        localized: "Corner Label is the curved text on Trio Glucose corner slots."
    )
    static let smallLineHint = String(
        localized: "Small Line is the text under the glucose on Trio Glucose circular slots, beside the ring on Trio Gauge rectangular slots, and the second line of Trio Chart. Trio IOB has a fixed layout."
    )
    static let markStaleAfterHint = String(
        localized: "Mark Stale After applies to every complication: once the reading is older than this, the glucose shows -- with the reading's age, and IOB and COB show -- when the loop has not run within that time.\n\nComplications can fall behind the phone, sometimes by a lot: with the watch app closed, watchOS limits how often they refresh. The Contact Image updates with every reading, so use it if you want every reading on your watch face."
    )
    static let colorModeHint = String(
        localized: "Color: the glucose number uses the same colors as the Trio app on your iPhone.\n\nMonochrome: the glucose number is white. This can be easier to read in the dark.\n\nThe ring and the chart line always keep their colors. Small text, like the trend arrow, is always white."
    )
    static let contactImageHint = String(
        localized: "Use this when the Trio complications fall behind. Your watch only lets complications update a few times an hour, so they can show old numbers. The Contact Image does not have this limit: it changes with every new reading.\n\nTrio draws your data into the photo of a contact on your iPhone. You pick what it shows, like glucose, trend, IOB, COB or the last loop. Add that contact to a watch face with the Contacts complication."
    )

    static func readOnWatchHint(cgmName: String) -> String {
        String(
            localized: "Your watch can get readings straight from your \(cgmName). This helps when your iPhone is out of reach.\n\nYour watch shows the readings from your iPhone first. If they stop coming, your watch reads the sensor itself. You then see a small watch symbol in the glucose bubble.\n\nTo turn this on or off, open your \(cgmName) settings and use “Read on Apple Watch”."
        )
    }

    let resolver: Resolver
    @ObservedObject var state: WatchConfig.StateModel

    @State private var shouldDisplayHint: Bool = false
    @State var hintDetent = PresentationDetent.large
    @State var selectedVerboseHint: AnyView?
    @State var hintLabel: String?
    @State private var decimalPlaceholder: Decimal = 0.0
    @State private var booleanPlaceholder: Bool = false

    @Environment(\.colorScheme) var colorScheme
    @Environment(AppState.self) var appState

    private func onDelete(offsets: IndexSet) {
        state.devices.remove(atOffsets: offsets)
        state.deleteGarminDevice()
    }

    private var previewState: ComplicationState {
        ComplicationState.sample(
            units: state.units.rawValue,
            settings: ComplicationSlotSettings(
                cornerValue: state.complicationCornerValue,
                secondaryValue: state.complicationSecondaryValue,
                staleMinutes: state.complicationStaleMinutes,
                colorMode: state.complicationColorMode
            ),
            ringStops: state.complicationRingStops
        )
    }

    private func hintRow(miniHint: String, label: String, hint: String) -> some View {
        HStack(alignment: .center) {
            Text(miniHint)
                .font(.footnote)
                .foregroundColor(.secondary)
                .lineLimit(nil)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(
                action: {
                    hintLabel = label
                    selectedVerboseHint = AnyView(Text(hint))
                    shouldDisplayHint.toggle()
                },
                label: {
                    Image(systemName: "questionmark.circle").accessibilityLabel(Text("More information"))
                }
            ).buttonStyle(BorderlessButtonStyle())
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var watchStatusRows: some View {
        if let status = state.watchStatus {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Last contact")
                    Spacer()
                    Text(status.receivedAt, style: .time).foregroundStyle(.secondary)
                }
                if let trigger = status.trigger {
                    HStack {
                        Text("Last sent on")
                        Spacer()
                        Text(Self.triggerDescription(trigger)).foregroundStyle(.secondary)
                    }
                }
                if status.preciseMode {
                    HStack {
                        Text("Live session")
                        Spacer()
                        Text(status.liveSessionRunning ? "running" : "not running")
                            .foregroundStyle(status.liveSessionRunning ? Color.secondary : Color.orange)
                    }
                }
                HStack {
                    Text("Motion & Fitness access")
                    Spacer()
                    Text(status.motionAuthorization)
                        .foregroundStyle(status.motionAuthorization == "authorized" ? Color.secondary : Color.orange)
                }
                if let stepSource = status.stepSource {
                    HStack {
                        Text("Step source")
                        Spacer()
                        switch stepSource {
                        case "motion": Text("Motion sensor (live)").foregroundStyle(.secondary)
                        case "healthKit": Text("Watch Health data (delayed)").foregroundStyle(.orange)
                        default: Text(stepSource).foregroundStyle(.secondary)
                        }
                    }
                }
                if let stepError = status.stepError {
                    Text("Step error: \(stepError)").foregroundStyle(.red)
                }
                if let liveSessionError = status.liveSessionError {
                    Text(liveSessionError).foregroundStyle(.orange)
                }
            }
            .font(.footnote)
        } else {
            Text("No status from the watch yet").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private static func triggerDescription(_ trigger: String) -> String {
        switch trigger {
        case "sensorWake": return String(localized: "Sensor wake")
        case "backgroundRefresh": return String(localized: "Background refresh")
        case "appActive": return String(localized: "Watch app opened")
        case "heartRate": return String(localized: "New heart rate")
        case "live": return String(localized: "Live session")
        case "settings": return String(localized: "Settings change")
        default: return trigger
        }
    }

    private func stepRow(_ label: LocalizedStringKey, _ steps: Int?) -> some View {
        HStack {
            Text(label)
            Spacer()
            if let steps {
                Text("\(steps)")
            } else {
                Text("--").foregroundStyle(.secondary)
            }
        }
    }

    /// Time of the newest value; marked when it is older than 5 minutes
    @ViewBuilder private func ageRow(_ date: Date?, now: Date) -> some View {
        HStack {
            Text("Updated").foregroundStyle(.secondary)
            Spacer()
            if let date {
                if state.isOutdated(date, now: now) {
                    Label {
                        Text(date, style: .time)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                    }
                    .foregroundStyle(.orange)
                    Text("outdated").foregroundStyle(.orange)
                } else {
                    Text(date, style: .time).foregroundStyle(.secondary)
                }
            } else {
                Text("No data").foregroundStyle(.secondary)
            }
        }
        .font(.footnote)
    }

    var body: some View {
        List {
            SettingInputSection(
                decimalValue: $decimalPlaceholder,
                booleanValue: $state.confirmBolusFaster,
                shouldDisplayHint: $shouldDisplayHint,
                selectedVerboseHint: Binding(
                    get: { selectedVerboseHint },
                    set: {
                        selectedVerboseHint = $0.map { AnyView($0) }
                        hintLabel = String(localized: "Confirm Bolus Faster")
                    }
                ),
                units: state.units,
                type: .boolean,
                label: String(localized: "Confirm Bolus Faster"),
                miniHint: String(localized: "Reduce the number of crown rotations required for bolus confirmation."),
                verboseHint: Text(
                    "Enabling this feature lowers the number of turns on the crown dial required when confirming a bolus."
                ),
                headerText: String(localized: "Apple Watch Configuration")
            )

            Section {
                VStack {
                    Picker(
                        selection: $state.watchUsageMode,
                        label: Text("Watch Usage Mode")
                    ) {
                        ForEach(WatchUsageMode.allCases) { selection in
                            Text(selection.displayName).tag(selection)
                        }
                    }.padding(.top)

                    HStack(alignment: .center) {
                        Text(
                            "Choose which actions can be started from the Apple Watch. See hint for more details."
                        )
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .lineLimit(nil)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(
                            action: {
                                hintLabel = String(localized: "Watch Usage Mode")
                                selectedVerboseHint =
                                    AnyView(
                                        VStack(alignment: .leading, spacing: 10) {
                                            Text(
                                                "Choose which actions can be started from the Apple Watch. Actions the selected mode does not allow are hidden on the watch and rejected by Trio."
                                            )
                                            VStack(alignment: .leading, spacing: 5) {
                                                Text("Companion (Default):").bold()
                                                Text("Bolus, carb and meal entries, overrides and temp targets.")
                                            }
                                            VStack(alignment: .leading, spacing: 5) {
                                                Text("Adjustments:").bold()
                                                Text("Overrides and temp targets only. No bolus, carb or meal entries.")
                                            }
                                            VStack(alignment: .leading, spacing: 5) {
                                                Text("View:").bold()
                                                Text(
                                                    "No treatments, overrides or temp targets. Alerts can still be snoozed from the watch."
                                                )
                                            }
                                        }
                                    )
                                shouldDisplayHint.toggle()
                            },
                            label: {
                                HStack {
                                    Image(systemName: "questionmark.circle").accessibilityLabel(Text("More information"))
                                }
                            }
                        ).buttonStyle(BorderlessButtonStyle())
                    }.padding(.top)
                }.padding(.bottom)
            }.settingsSearchTarget(label: String(localized: "Watch Usage Mode"))

            SettingInputSection(
                decimalValue: $decimalPlaceholder,
                booleanValue: $state.showForecastWatch,
                shouldDisplayHint: $shouldDisplayHint,
                selectedVerboseHint: Binding(
                    get: { selectedVerboseHint },
                    set: {
                        selectedVerboseHint = $0.map { AnyView($0) }
                        hintLabel = String(localized: "Show forecast on Watch")
                    }
                ),
                units: state.units,
                type: .boolean,
                label: String(localized: "Show Forecast on Watch"),
                miniHint: String(localized: "Shows forecast on the Apple Watch"),
                verboseHint: Text(
                    "Enable this feature to show the forecast on the Apple Watch"
                )
            )

            SettingInputSection(
                decimalValue: $decimalPlaceholder,
                booleanValue: $state.useCriticalAlertsWatch,
                shouldDisplayHint: $shouldDisplayHint,
                selectedVerboseHint: Binding(
                    get: { selectedVerboseHint },
                    set: {
                        selectedVerboseHint = $0.map { AnyView($0) }
                        hintLabel = String(localized: "Critical Alerts on Watch")
                    }
                ),
                units: state.units,
                type: .boolean,
                label: String(localized: "Critical Alerts on Watch"),
                miniHint: String(localized: "The watch’s urgent low alarm sounds through Silent Mode"),
                verboseHint: Text(
                    "When this is on, the urgent low alarm the watch raises for its own readings sounds even in Silent Mode. The watch asks for permission the first time."
                )
            )

            SettingInputSection(
                decimalValue: $decimalPlaceholder,
                booleanValue: $state.watchBatteryToNightscout,
                shouldDisplayHint: $shouldDisplayHint,
                selectedVerboseHint: Binding(
                    get: { selectedVerboseHint },
                    set: {
                        selectedVerboseHint = $0.map { AnyView($0) }
                        hintLabel = String(localized: "Watch Battery to Nightscout")
                    }
                ),
                units: state.units,
                type: .boolean,
                label: String(localized: "Watch Battery to Nightscout"),
                miniHint: String(localized: "Adds the watch’s battery to the device status Trio uploads"),
                verboseHint: Text(
                    "When this is on, the watch reports its battery level and charging to the iPhone, and Trio adds it to the device status it uploads to Nightscout, where followers such as LoopFollow can show it. Off by default: anyone who can see your Nightscout sees it too."
                )
            )

            if state.cgmSharesWithWatch {
                Section(
                    header: Text("Glucose on the Watch"),
                    footer: hintRow(
                        miniHint: String(
                            localized: "Your watch can read your \(state.cgmName) by itself when your iPhone is out of reach."
                        ),
                        label: String(localized: "Read on Apple Watch"),
                        hint: Self.readOnWatchHint(cgmName: state.cgmName)
                    ),
                    content: {
                        HStack {
                            Text("Read on Apple Watch")
                            Spacer()
                            Text(state.watchReadsSensor ? "On" : "Off").foregroundStyle(.secondary)
                        }
                        NavigationLink(String(localized: "Open CGM Settings")) {
                            CGMSettings.RootView(
                                resolver: resolver,
                                displayClose: false,
                                bluetoothManager: resolver.resolve(BluetoothStateManager.self)!
                            )
                        }
                        .foregroundStyle(Color.accentColor)
                    }
                ).listRowBackground(Color.chart)

                Section(
                    footer: Text(
                        "When your iPhone stops getting readings, your watch sends its own readings to Nightscout, so your followers still see them.\n\nYour watch needs internet for this, through your iPhone, Wi-Fi or cellular. Without it, the watch sends the readings later, up to one day after they were taken."
                    ),
                    content: {
                        Toggle("Upload Watch Readings to Nightscout", isOn: $state.uploadWatchReadingsToNightscout)
                    }
                ).listRowBackground(Color.chart)
            }

            SettingInputSection(
                decimalValue: $decimalPlaceholder,
                booleanValue: $state.watchActivityEnabled,
                shouldDisplayHint: $shouldDisplayHint,
                selectedVerboseHint: Binding(
                    get: { selectedVerboseHint },
                    set: {
                        selectedVerboseHint = $0.map { AnyView($0) }
                        hintLabel = String(localized: "Heart Rate and Steps from Watch")
                    }
                ),
                units: state.units,
                type: .boolean,
                label: String(localized: "Heart Rate and Steps from Watch"),
                miniHint: String(
                    localized: "The Trio watch app sends heart rate and steps directly to Trio, also while the iPhone is locked."
                ),
                verboseHint: VStack(alignment: .leading, spacing: 10) {
                    Text("Default: OFF").bold()
                    Text(
                        "When enabled, the Trio watch app reads heart rate and steps on the Apple Watch and sends them directly to Trio on the iPhone. The data does not pass through the iPhone's Apple Health store, which cannot be read while the iPhone is locked."
                    )
                    Text(
                        "Steps are counted by the watch's motion sensors. Heart rate is read from the watch's own health data, so the watch asks for access once. The watch must be worn and unlocked."
                    )
                    Text(
                        "With \"Read on Apple Watch\" on for a G7, the sensor wakes the Trio watch app about every 5 minutes. Each time, the watch sends heart rate and steps. This needs no workout and little extra battery. Without it, the watch sends only when watchOS allows, often only every 15 minutes or more."
                    )
                    Text(
                        "Without a workout, the watch measures heart rate only now and then. The newest value can therefore be older than 5 minutes even though data arrives every 5 minutes."
                    )
                    Text(
                        "Values older than 5 minutes are marked as outdated. The data is kept for 24 hours. Turning this off deletes the stored data."
                    )
                    Text(
                        "When Boost is on, it adds these steps and heart rate to what Apple Health and the iPhone count, taking the larger step count, so this data can change insulin delivery. Boost ignores watch steps that are more than 10 minutes old or have gaps. Steps from the watch's Health data (delayed) are used to detect activity, but never to raise insulin for inactivity."
                    ).bold()
                    Text(
                        "This is not medical advice. Discuss how activity data is used for dosing with your care team."
                    )
                },
                headerText: String(localized: "Apple Watch Sensor Data")
            )

            if state.watchActivityEnabled {
                SettingInputSection(
                    decimalValue: $decimalPlaceholder,
                    booleanValue: $state.watchActivityPreciseMode,
                    shouldDisplayHint: $shouldDisplayHint,
                    selectedVerboseHint: Binding(
                        get: { selectedVerboseHint },
                        set: {
                            selectedVerboseHint = $0.map { AnyView($0) }
                            hintLabel = String(localized: "Precise Mode (Workout)")
                        }
                    ),
                    units: state.units,
                    type: .boolean,
                    label: String(localized: "Precise Mode (Workout)"),
                    miniHint: String(localized: "Heart rate and steps every minute, at the cost of battery."),
                    verboseHint: VStack(alignment: .leading, spacing: 10) {
                        Text("Default: OFF").bold()
                        Text(
                            "The Trio watch app runs a workout session in the background. Only this keeps the app running and the heart rate sensor measuring continuously, so data is sent every minute. The workout is not saved."
                        )
                        Text(
                            "This uses noticeably more watch battery. The workout icon shows on the watch face. Starting a workout in another app ends Trio's session; open the Trio watch app or tap \"Start Live Session on Watch\" to restart it."
                        )
                    }
                )

                if !state.watchActivityPreciseMode, !state.watchReadsSensor {
                    Section {
                        Text(
                            "\"Read on Apple Watch\" is off, so the sensor does not wake the watch. Data arrives only when watchOS allows, often only every 15 minutes or more."
                        )
                        .font(.footnote)
                        .foregroundStyle(.orange)
                    }.listRowBackground(Color.chart)
                }

                Section(
                    header: Text("Received from Apple Watch"),
                    footer: Text(
                        "Values older than 5 minutes are outdated and are not live data. Step counts for 15, 30 and 60 minutes show \"--\" when data is outdated or minutes are missing. They end at the newest minute received, usually 1–2 minutes ago."
                    ),
                    content: {
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            VStack(spacing: 8) {
                                HStack {
                                    Text("Heart Rate")
                                    Spacer()
                                    if let heartRate = state.latestHeartRate {
                                        Text("\(Int(heartRate.bpm.rounded())) bpm")
                                    } else {
                                        Text("No data").foregroundStyle(.secondary)
                                    }
                                }
                                ageRow(state.latestHeartRate?.date, now: context.date)
                                Divider()
                                // Shown only while the data is current and complete; "--" otherwise
                                let isOutdated = state.isOutdated(state.lastStepUpdate, now: context.date)
                                let recent: WatchRecentSteps? = isOutdated ? nil : state.recentSteps
                                stepRow("Steps (last 15 min)", recent?.last15Minutes)
                                stepRow("Steps (last 30 min)", recent?.last30Minutes)
                                stepRow("Steps (last 60 min)", recent?.last60Minutes)
                                HStack {
                                    Text("Steps (today)")
                                    Spacer()
                                    Text("\(state.stepsToday)")
                                }
                                ageRow(state.lastStepUpdate, now: context.date)
                            }
                        }

                        watchStatusRows

                        if state.watchActivityPreciseMode {
                            Button("Start Live Session on Watch") {
                                state.startLiveSessionOnWatch()
                            }
                            if let error = state.liveSessionStartError {
                                Text(error).font(.footnote).foregroundStyle(.red)
                            }
                        }
                    }
                ).listRowBackground(Color.chart)
            }

            Section(
                header: Text("Complication Settings"),
                content: {
                    VStack {
                        Picker("Corner Label", selection: $state.complicationCornerValue) {
                            ForEach(WatchComplicationValue.allCases) { value in
                                Text(value.displayName).tag(value)
                            }
                        }.padding(.top)
                        hintRow(
                            miniHint: String(localized: "Curved text on Trio Glucose corner slots."),
                            label: String(localized: "Corner Label"),
                            hint: Self.cornerLabelHint
                        )
                    }
                }
            ).listRowBackground(Color.chart)

            Section {
                VStack {
                    Picker("Small Line", selection: $state.complicationSecondaryValue) {
                        ForEach(WatchComplicationValue.allCases) { value in
                            Text(value.displayName).tag(value)
                        }
                    }.padding(.top)
                    hintRow(
                        miniHint: String(localized: "Second line on Trio Glucose, Trio Gauge and Trio Chart."),
                        label: String(localized: "Small Line"),
                        hint: Self.smallLineHint
                    )
                }
            }.listRowBackground(Color.chart)

            Section {
                VStack {
                    Stepper(
                        value: $state.complicationStaleMinutes,
                        in: WatchComplicationDefaults.staleMinutesRange,
                        step: WatchComplicationDefaults.staleMinutesStep
                    ) {
                        HStack {
                            Text("Mark Stale After")
                            Spacer()
                            Text("\(state.complicationStaleMinutes) min").foregroundStyle(.secondary)
                        }
                    }.padding(.top)
                    hintRow(
                        miniHint: String(localized: "Show -- once data is older than this. Complications can lag."),
                        label: String(localized: "Mark Stale After"),
                        hint: Self.markStaleAfterHint
                    )
                }
            }.listRowBackground(Color.chart)

            Section {
                VStack {
                    Picker("Color Mode", selection: $state.complicationColorMode) {
                        ForEach(WatchComplicationColorMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }.padding(.top)
                    hintRow(
                        miniHint: String(localized: "Glucose number in color or in white."),
                        label: String(localized: "Color Mode"),
                        hint: Self.colorModeHint
                    )
                }
            }.listRowBackground(Color.chart)

            Section {
                NavigationLink("Complication Previews") {
                    WatchComplicationPreviewsView(preview: previewState)
                }.foregroundStyle(Color.accentColor)
            }.listRowBackground(Color.chart)

            Section(
                header: Text("Contact Image"),
                footer: hintRow(
                    miniHint: String(
                        localized: "Use this if the Trio complications lag. It shows every new reading on your watch face."
                    ),
                    label: String(localized: "Contact Image"),
                    hint: Self.contactImageHint
                ),
                content: {
                    VStack {
                        HStack {
                            NavigationLink("Contacts Configuration") {
                                ContactImage.RootView(resolver: resolver)
                            }.foregroundStyle(Color.accentColor)
                        }
                    }
                }
            ).listRowBackground(Color.chart)
        }
        .listSectionSpacing(sectionSpacing)
        .contentMargins(.bottom, 40, for: .scrollContent)
        // back from the CGM's settings
        .onAppear { state.refreshWatchSensor() }
        .sheet(isPresented: $shouldDisplayHint) {
            SettingInputHintView(
                hintDetent: $hintDetent,
                shouldDisplayHint: $shouldDisplayHint,
                hintLabel: hintLabel ?? "",
                hintText: selectedVerboseHint ?? AnyView(EmptyView()),
                sheetTitle: String(localized: "Help", comment: "Help sheet title")
            )
        }
        .navigationTitle("Apple Watch")
        .navigationBarTitleDisplayMode(.automatic)
        .settingsHighlightScroll()
        .scrollContentBackground(.hidden)
        .background(appState.trioBackgroundColor(for: colorScheme))
    }
}

private struct WatchComplicationPreviewsView: View {
    let preview: ComplicationState

    @Environment(\.colorScheme) var colorScheme
    @Environment(AppState.self) var appState

    var body: some View {
        List {
            Section(
                footer: Text(
                    "Previews use sample data in your units and follow your complication settings. Add them from the watch face editor under Trio. Corner slots curve the label round the face."
                ),
                content: {
                    ForEach(ComplicationKind.allCases) { kind in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(kind.displayName).font(.headline)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 10) {
                                    ForEach(kind.slots.filter { $0 != .inline }, id: \.self) { slot in
                                        ComplicationPreview(kind: kind, slot: slot, state: preview)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                            Text(kind.summary)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                }
            ).listRowBackground(Color.chart)
        }
        .navigationTitle("Complication Previews")
        .navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden)
        .background(appState.trioBackgroundColor(for: colorScheme))
    }
}
