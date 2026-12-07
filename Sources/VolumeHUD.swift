// VolumeHUD.swift
//
// EdgePad's own on-screen volume indicator, styled after the macOS 26+
// system indicator: a Liquid Glass panel that drops in under the menu
// bar at the top-right of the screen, with a "Volume" title, the current
// percentage, a speaker glyph, and the system slider.
//
// The panel content is SwiftUI so it can use the real `.glassEffect()`
// modifier and the native macOS 26 Slider — the same building blocks
// Apple's own controls use — instead of an approximation. When built
// with an older SDK, or run on macOS 13–15, it falls back to a frosted
// material background.
//
// Why this exists alongside NativeHUD: NativeHUD drives the private
// OSDManager, which newer macOS releases may silently ignore. This
// window uses only public APIs, so feedback always appears.

import AppKit
import SwiftUI

@MainActor
public final class VolumeHUD {

    private var window: NSPanel?
    private let model = VolumeHUDModel()
    private var hideWorkItem: DispatchWorkItem?
    private var hideGeneration = 0
    private var isShowing = false

    /// How long the panel stays visible after the last update.
    public var visibleDuration: TimeInterval = 1.4

    public init() {}

    /// Show (or update) the indicator at `value` (0...1).
    public func show(volume value: Float, muted: Bool = false) {
        ensureWindow()
        guard let window else { return }

        let level = Double(max(0, min(1, value)))
        model.level = level
        model.muted = muted || level <= 0.001

        hideGeneration &+= 1   // cancels any pending / in-flight hide
        if !isShowing {
            present(window)
        }
        scheduleHide()
    }

    public func hide() {
        hideWorkItem?.cancel()
        hideGeneration &+= 1
        isShowing = false
        window?.orderOut(nil)
    }

    // MARK: - Layout constants

    fileprivate static let width: CGFloat = 300
    fileprivate static let cornerRadius: CGFloat = 16
    private static let screenMargin: CGFloat = 4
    /// Drop-in distance for the appear animation.
    private static let slideOffset: CGFloat = 8

    // MARK: - Window

    private func ensureWindow() {
        if window != nil { return }

        let hosting = NSHostingView(rootView: VolumeHUDView(model: model))
        let size = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: size)

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The glass draws its own soft shadow; a window shadow would add
        // a hard rectangular edge around it.
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = hosting

        window = panel
    }

    /// Top-right of the screen under the cursor, just below the menu bar —
    /// where macOS 26 shows its own volume / brightness indicators.
    private func targetFrame(for window: NSWindow) -> NSRect {
        let size = window.frame.size
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(origin: .zero, size: size)
        return NSRect(
            x: visible.maxX - size.width - Self.screenMargin,
            y: visible.maxY - size.height - Self.screenMargin,
            width: size.width,
            height: size.height
        )
    }

    // MARK: - Animations

    private func present(_ window: NSPanel) {
        isShowing = true
        let final = targetFrame(for: window)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if window.isVisible {
            // Caught mid-fade-out: just bring it back.
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                window.animator().alphaValue = 1
                window.animator().setFrame(final, display: true)
            }
            return
        }

        var start = final
        if !reduceMotion { start.origin.y += Self.slideOffset }
        window.setFrame(start, display: false)
        window.alphaValue = 0
        window.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1.0)
            window.animator().alphaValue = 1
            window.animator().setFrame(final, display: true)
        }
    }

    private func scheduleHide() {
        hideWorkItem?.cancel()
        let generation = hideGeneration
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.dismiss(generation: generation)
            }
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + visibleDuration, execute: item)
    }

    private func dismiss(generation: Int) {
        guard let window, generation == hideGeneration else { return }
        isShowing = false
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var end = window.frame
        if !reduceMotion { end.origin.y += Self.slideOffset / 2 }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.28
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            window.animator().alphaValue = 0
            window.animator().setFrame(end, display: true)
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // Skip if a new update arrived while we were fading.
                guard let self, generation == self.hideGeneration else { return }
                self.window?.orderOut(nil)
            }
        })
    }
}

// MARK: - SwiftUI content

@MainActor
private final class VolumeHUDModel: ObservableObject {
    @Published var level: Double = 0
    @Published var muted = false
}

private struct VolumeHUDView: View {
    @ObservedObject var model: VolumeHUDModel

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: VolumeHUD.cornerRadius, style: .continuous)
    }

    private var shownLevel: Double { model.muted ? 0 : model.level }
    private var percent: Int { Int((model.level * 100).rounded()) }

    var body: some View {
        glass(content)
            // Room for the glass's own shadow inside the clear window.
            .padding(12)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Volume")
            .accessibilityValue(model.muted ? "Muted" : "\(percent) percent")
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Volume")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(model.muted ? "Muted" : "\(percent)%")
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Image(systemName: model.muted ? "speaker.slash.fill" : "speaker.wave.3.fill",
                      variableValue: shownLevel)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(model.muted ? .secondary : .primary)
                    .frame(width: 22, alignment: .center)

                // The real system slider: on macOS 26+ it renders with the
                // Liquid Glass track and knob. Read-only (the window ignores
                // mouse events), it just mirrors the current volume.
                Slider(value: .constant(shownLevel), in: 0...1)
                    .labelsHidden()
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(width: VolumeHUD.width - 24)
        .animation(.easeOut(duration: 0.12), value: shownLevel)
    }

    @ViewBuilder
    private func glass<V: View>(_ view: V) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            view.glassEffect(.regular, in: shape)
        } else {
            fallback(view)
        }
        #else
        fallback(view)
        #endif
    }

    private func fallback<V: View>(_ view: V) -> some View {
        view
            .background(.ultraThinMaterial, in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.15), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
    }
}
