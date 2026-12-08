// TabSwitchController.swift
//
// Top-edge browser tab switching. Each `stepSize` of finger travel along
// the edge posts one Ctrl+Tab (drag right → next tab) or Ctrl+Shift+Tab
// (drag left → previous tab) to the frontmost app. Those shortcuts work in
// Safari, Chrome, Firefox, Edge, Brave, Opera, Arc and Vivaldi.
//
// Delta is "signed travel since drag start", so we only post the
// difference between the step count we've reached and the one we've
// already sent. Reversing mid-drag walks back the way it came.

import CoreGraphics
import Foundation

@MainActor
final class TabSwitchController {

    /// Normalized trackpad travel per tab. 0.12 ≈ 8 tabs across the
    /// full width of the trackpad — coarse enough that a light touch
    /// doesn't skip past the tab you wanted.
    var stepSize: Float = 0.12

    /// Hard cap on tabs switched per frame, so a fast flick can't
    /// fire a burst of 20 shortcuts at once.
    private let maxStepsPerFrame = 3

    private var stepsSent = 0

    private static let kVK_Tab: CGKeyCode = 0x30

    func begin() {
        stepsSent = 0
    }

    func handleDelta(_ delta: Float) {
        let target = Int(delta / stepSize)   // truncates toward zero
        var sentThisFrame = 0
        while stepsSent < target, sentThisFrame < maxStepsPerFrame {
            postTabShortcut(forward: true)
            stepsSent += 1
            sentThisFrame += 1
        }
        while stepsSent > target, sentThisFrame < maxStepsPerFrame {
            postTabShortcut(forward: false)
            stepsSent -= 1
            sentThisFrame += 1
        }
        if sentThisFrame > 0 {
            NSLog("[TAB] delta=\(String(format: "%.3f", delta)) → step \(stepsSent)")
        }
    }

    private static let kVK_Control: CGKeyCode = 0x3B
    private static let kVK_Shift: CGKeyCode = 0x38

    /// Chrome reads the live modifier state, not just the flags on the
    /// Tab event, so press Control (and Shift) as real keys around Tab —
    /// the same sequence a person's fingers produce.
    private func postTabShortcut(forward: Bool) {
        let src = CGEventSource(stateID: .hidSystemState)
        let ctrl: CGEventFlags = .maskControl
        let ctrlShift: CGEventFlags = [.maskControl, .maskShift]
        let held = forward ? ctrl : ctrlShift

        var sequence: [(CGKeyCode, Bool, CGEventFlags)] = [(Self.kVK_Control, true, ctrl)]
        if !forward { sequence.append((Self.kVK_Shift, true, ctrlShift)) }
        sequence.append((Self.kVK_Tab, true, held))
        sequence.append((Self.kVK_Tab, false, held))
        if !forward { sequence.append((Self.kVK_Shift, false, ctrl)) }
        sequence.append((Self.kVK_Control, false, []))

        for (key, down, flags) in sequence {
            guard let event = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: down) else {
                NSLog("[TAB] ✗ CGEvent returned nil")
                continue
            }
            event.flags = flags
            event.post(tap: .cghidEventTap)
        }
    }
}
