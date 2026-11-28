@testable import NativeCowKit
import Testing

/// One test per row of the states matrix in docs/ui.md §4.
struct StatesMatrix {
    @Test
    func connected() {
        let state = WarpState.previewConnected
        #expect(state.phase == .connected)
        #expect(state.title == "Connected")
        #expect(state.subtitle == "acme · Zero Trust")
        #expect(state.toggleIsOn)
        #expect(state.toggleEnabled)
        #expect(state.banner == nil)
        #expect(state.showsTelemetry)
    }

    @Test
    func connecting() {
        let state = WarpState.previewConnecting
        #expect(state.phase == .connecting)
        #expect(state.title == "Connecting…")
        #expect(state.toggleIsOn)
        #expect(state.toggleEnabled)
        #expect(state.banner == .connecting(canCancel: true))
        #expect(!state.showsTelemetry)
    }

    @Test
    func disconnected() {
        let state = WarpState.previewDisconnected
        #expect(state.phase == .disconnected)
        #expect(state.title == "Disconnected")
        #expect(!state.toggleIsOn)
        #expect(state.toggleEnabled)
        #expect(state.banner == nil)
        #expect(!state.showsTelemetry)
    }

    @Test
    func daemonDown() {
        let state = WarpState.previewDaemonDown
        #expect(state.phase == .daemonDown)
        #expect(state.title == "Daemon Stopped")
        #expect(!state.toggleIsOn)
        #expect(!state.toggleEnabled)
        #expect(state.banner == .daemonDown)
        #expect(!state.showsTelemetry)
    }

    @Test
    func switchLocked() {
        let state = WarpState.previewLocked
        #expect(state.phase == .connected)
        #expect(state.title == "Connected")
        #expect(state.toggleIsOn)
        #expect(!state.toggleEnabled)
        #expect(state.banner == .locked(overrideEndsInSecs: nil))
        #expect(state.showsTelemetry)
    }

    @Test
    func reauthRequired() {
        let state = WarpState.previewReauth
        #expect(state.phase == .reauthRequired)
        #expect(state.title == "Sign-In Required")
        #expect(!state.toggleIsOn)
        #expect(!state.toggleEnabled)
        #expect(state.banner == .reauth)
    }

    @Test
    func paused() {
        let state = WarpState.previewPaused
        #expect(state.phase == .paused)
        #expect(state.title == "Paused")
        #expect(!state.toggleIsOn)
        #expect(state.toggleEnabled)
        #expect(state.banner == .paused)
    }
}

struct StateRules {
    @Test
    func daemonDownBeatsReauthBeatsLocked() {
        var state = WarpState.previewLocked
        state.status?.reason = "RegistrationMissing"
        #expect(state.banner == .reauth)
        state.daemonAvailable = false
        #expect(state.banner == .daemonDown)
    }

    @Test
    func activeOverrideUnlocksTheSwitch() {
        let state = WarpState.previewLocked.with { $0.override = Override(isSet: true, endsInSecs: 600) }
        #expect(state.toggleEnabled)
        #expect(state.banner == .locked(overrideEndsInSecs: 600))
    }

    @Test
    func aRunningOverrideIsShownEvenIfTheSwitchReadsAsFree() {
        let state = WarpState.previewConnected.with { $0.override = Override(isSet: true, endsInSecs: 600) }
        #expect(state.banner == .locked(overrideEndsInSecs: 600))
    }

    @Test
    func lockOnlyShowsWhileConnected() {
        let state = WarpState.previewDisconnected.with { $0.policy?.switchLock = .locked }
        #expect(state.banner == nil)
        #expect(state.toggleEnabled)
    }

    @Test
    func nothingKnownYetOffersNothing() {
        let state = WarpState()
        #expect(state.phase == .disconnected)
        #expect(state.subtitle == nil)
        #expect(state.banner == nil)
        #expect(!state.toggleEnabled)
    }

    @Test
    func theLockAlsoHoldsWhileConnecting() {
        let state = WarpState.previewConnecting.with { $0.policy?.switchLock = .locked }
        #expect(!state.toggleEnabled)
        #expect(state.banner == .connecting(canCancel: false))
    }

    @Test
    func theTunnelCannotBeTurnedOffBeforeThePolicyIsKnown() {
        let state = WarpState.previewConnected.with { $0.policy = nil }
        #expect(!state.toggleEnabled)
        #expect(WarpState.previewConnecting.with { $0.policy = nil }.banner == .connecting(canCancel: false))
    }

    /// `{}` parses as a policy; it must not read as "the switch is free".
    @Test
    func aPolicyThatDoesNotMentionTheLockAllowsNothing() {
        let state = WarpState.previewConnected.with { $0.policy = Policy() }
        #expect(!state.toggleEnabled)
        #expect(state.banner == nil)
        #expect(state.with { $0.override = Override(isSet: true, endsInSecs: 60) }.toggleEnabled)
    }

    @Test(arguments: [WarpState.previewDaemonDown, .previewReauth])
    func settingsWithNobodyToSendThemToAreHidden(_ unreachable: WarpState) {
        let state = unreachable.with {
            $0.policy?.allowModeSwitch = true
            $0.vnets?.networks.append(VirtualNetwork(id: "2", name: "staging"))
        }
        #expect(!state.showsModePicker)
        #expect(!state.showsVnetPicker)
    }

    @Test
    func statsWithNothingInThemAreNotShown() {
        let state = WarpState.previewConnected.with { $0.stats = TunnelStats() }
        #expect(!state.showsTelemetry)
    }

    @Test
    func consumerAccountHasNoZeroTrustSuffix() {
        let state = WarpState(registration: Registration(accountType: "free", organization: "home"))
        #expect(state.subtitle == "home")
    }

    /// The recorded `team` profile: no mode switching, one network, so the controls section is empty.
    @Test
    func recordedProfileHidesThePickers() throws {
        let state = try WarpState(
            policy: WarpParser.policy(fixture("settings-list")),
            vnets: WarpParser.virtualNetworks(fixture("vnet"))
        )
        #expect(!state.showsModePicker)
        #expect(!state.showsVnetPicker)
    }

    @Test
    func pickersAppearWhenTheProfileAllowsThem() {
        #expect(WarpState.previewAllControls.showsModePicker)
        #expect(WarpState.previewAllControls.showsVnetPicker)
    }
}
