// AudioActivity.swift
//
// "Is something on this Mac making sound right now?" via CoreAudio.
// Used by ContextDetector to flip top-edge to mediaScrub when the user
// is in a browser with audio playing — covers sites like X, LinkedIn,
// embedded video players, etc. that don't publish meaningful AX video
// semantics for our click-based detection.
//
// CoreAudio is a coarse signal: it tells us "the default output device
// is being driven by some process" without identifying the process or
// telling us if there's a controllable timeline. Combined with the
// frontmost-is-browser gate, that's good enough for the common case
// (user clicks video → audio starts → top edge scrubs via arrow keys
// because the video now has keyboard focus).

import CoreAudio
import Foundation

public enum AudioActivity {

    /// True if the default output device reports any process actively
    /// pushing audio through it. Returns false if CoreAudio cannot
    /// answer — never throws or hangs.
    public static func isPlaying() -> Bool {
        guard let deviceID = defaultOutputDevice() else { return false }
        return deviceIsRunningSomewhere(deviceID)
    }

    /// True if `bundleID` (or one of its helper processes) is pushing
    /// audio right now. Uses CoreAudio's per-process objects (macOS 14+),
    /// so Spotify playing in the background no longer makes a silent
    /// browser look like it's showing a video. Falls back to the
    /// device-wide check on older macOS or if CoreAudio can't answer.
    public static func isPlaying(fromApp bundleID: String) -> Bool {
        if #available(macOS 14.0, *), let active = bundleIDsPlayingOutput() {
            let prefixes = audioBundlePrefixes(for: bundleID)
            let match = active.first { id in
                let lower = id.lowercased()
                return prefixes.contains { lower.hasPrefix($0) }
            }
            NSLog("[AUD] playing=\(active) frontmost=\(bundleID) → \(match != nil)")
            return match != nil
        }
        return isPlaying()
    }

    /// Bundle-ID prefixes whose audio counts as coming from `bundleID`.
    /// Chromium browsers and Electron apps play through "<bid>.helper";
    /// Safari plays through WebKit's GPU / WebContent processes; Firefox
    /// through its plugin-container.
    private static func audioBundlePrefixes(for bundleID: String) -> [String] {
        var prefixes = [bundleID.lowercased()]
        switch bundleID {
        case "com.apple.Safari", "com.apple.SafariTechnologyPreview":
            prefixes.append("com.apple.webkit")
        case "org.mozilla.firefox":
            prefixes.append("org.mozilla.plugincontainer")
        default:
            break
        }
        return prefixes
    }

    @available(macOS 14.0, *)
    private static func bundleIDsPlayingOutput() -> [String]? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var listAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope:    kAudioObjectPropertyScopeGlobal,
            mElement:  kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &listAddr, 0, nil, &size) == noErr else { return nil }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        guard count > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(system, &listAddr, 0, nil, &size, &objects) == noErr else { return nil }

        var result: [String] = []
        for obj in objects {
            var running: UInt32 = 0
            var runSize = UInt32(MemoryLayout<UInt32>.size)
            var runAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningOutput,
                mScope:    kAudioObjectPropertyScopeGlobal,
                mElement:  kAudioObjectPropertyElementMain
            )
            guard AudioObjectGetPropertyData(obj, &runAddr, 0, nil, &runSize, &running) == noErr,
                  running != 0 else { continue }

            var name: Unmanaged<CFString>?
            var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            var nameAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyBundleID,
                mScope:    kAudioObjectPropertyScopeGlobal,
                mElement:  kAudioObjectPropertyElementMain
            )
            let status = withUnsafeMutablePointer(to: &name) {
                AudioObjectGetPropertyData(obj, &nameAddr, 0, nil, &nameSize, $0)
            }
            if status == noErr, let cf = name?.takeRetainedValue() {
                result.append(cf as String)
            }
        }
        return result
    }

    private static func defaultOutputDevice() -> AudioDeviceID? {
        var device: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope:    kAudioObjectPropertyScopeGlobal,
            mElement:  kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr, 0, nil, &size, &device
        )
        guard status == noErr, device != 0 else { return nil }
        return device
    }

    private static func deviceIsRunningSomewhere(_ device: AudioDeviceID) -> Bool {
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope:    kAudioObjectPropertyScopeGlobal,
            mElement:  kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &running)
        return status == noErr && running != 0
    }
}
