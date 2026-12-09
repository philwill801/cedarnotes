import Foundation
import AppKit
import CoreAudio

/// Watches for meetings: fires when the Mac's microphone is in use by a known
/// conferencing app or a browser (covers Zoom, Teams, Meet, Webex, FaceTime, etc.).
final class MeetingDetector {
    /// Conferencing apps that strongly imply a call when the mic is live.
    static let conferencingBundleIDs: Set<String> = [
        "us.zoom.xos",
        "com.microsoft.teams",
        "com.microsoft.teams2",
        "com.microsoft.skypeforbusiness",
        "com.webex.meetingmanager",
        "com.cisco.webexmeetings",
        "Cisco-Spark.Spark",
        "com.apple.FaceTime",
        "com.tinyspeck.slackmacgap",
        "com.hnc.Discord",
        "com.apple.telephonutilities.faceTime",
        // Ad-hoc call apps
        "net.whatsapp.WhatsApp",
        "org.whispersystems.signal-desktop",
        "ru.keepcoder.Telegram",
        "com.apple.iChat",
        "com.logmein.GoToMeeting",
        "com.bluejeans.BlueJeans",
        "com.tuple.app",
        "app.pop.Pop",
        "com.loom.desktop",
        "com.readdle.Spark",
        "us.zoom.xos.Zoom",
        "com.skype.skype",
        "com.google.Chrome.app.kjgfgldnnfoeklkmfkjfagphfepbbdan",
    ]

    static func detectorTests() -> [(String, Bool)] {
        [
            ("Detect: common ad-hoc call apps are recognised", ["net.whatsapp.WhatsApp", "ru.keepcoder.Telegram", "org.whispersystems.signal-desktop", "com.skype.skype", "us.zoom.xos"].allSatisfy { conferencingBundleIDs.contains($0) }),
            ("Detect: browsers are not treated as conferencing apps", conferencingBundleIDs.isDisjoint(with: browserBundleIDs)),
        ]
    }

    /// Browsers can host Meet/Teams/Zoom web calls.
    static let browserBundleIDs: Set<String> = [
        "com.google.Chrome",
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
        "org.mozilla.firefox",
        "com.microsoft.edgemac",
        "com.brave.Browser",
        "com.operasoftware.Opera",
        "com.vivaldi.Vivaldi",
        "company.thebrowser.Browser",
        "com.orionbrowser.orion",
    ]

    struct Detection {
        let active: Bool
        let appName: String
    }

    /// True when a call is likely active, plus the app to blame it on.
    static func check() -> Detection {
        guard microphoneInUse() else { return Detection(active: false, appName: "") }
        let running = NSWorkspace.shared.runningApplications
        if let conf = running.first(where: { app in
            guard let id = app.bundleIdentifier else { return false }
            return conferencingBundleIDs.contains(id)
        }) {
            return Detection(active: true, appName: conf.localizedName ?? "Call")
        }
        if let browser = running.first(where: { app in
            guard let id = app.bundleIdentifier else { return false }
            return browserBundleIDs.contains(id)
        }) {
            return Detection(active: true, appName: browser.localizedName ?? "Browser call")
        }
        // Mic in use by something unknown: still probably a call, label it from the frontmost app.
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "Call"
        return Detection(active: true, appName: front)
    }

    /// True when any process is using the default input device.
    static func microphoneInUse() -> Bool {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return false }

        var isRunning: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        var runningAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        status = AudioObjectGetPropertyData(deviceID, &runningAddress, 0, nil, &size, &isRunning)
        guard status == noErr else { return false }
        return isRunning != 0
    }
}
