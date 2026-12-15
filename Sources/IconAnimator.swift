import AppKit

/// Draws and animates the menu bar icon: three stacked squares.
///
/// - Normal: plain menu bar icon (white in a dark menu bar, black in a light one).
/// - Working: the three squares cycle through red, green and blue.
/// - Done: all go green with a tick, hold, then fade back to normal.
/// - Failed: all go red, then settle to normal with a "!" beside them.
@MainActor
final class IconAnimator: NSObject {
    enum Base: Equatable {
        case normal
        case dimmed            // paused / Resolve open
        case badge(String)     // "!" or "?"
    }

    private enum Flash { case success, failure }

    private weak var button: NSStatusBarButton?
    private var base: Base = .normal
    private var working = false
    private var workStart = Date()
    private var flash: Flash?
    private var flashStart = Date()
    private var timer: Timer?

    // Timings (seconds)
    private let minimumWorkingTime: TimeInterval = 1.6   // so a quick backup still shows the colours
    private let holdTime: TimeInterval = 1.4
    private let fadeTime: TimeInterval = 1.0

    init(button: NSStatusBarButton) {
        self.button = button
        super.init()
        render()
    }

    func setBase(_ newBase: Base) {
        base = newBase
        if timer == nil { render() }
    }

    func setWorking(_ isWorking: Bool) {
        if isWorking && !working {
            working = true
            flash = nil
            workStart = Date()
            startTimer()
        } else if !isWorking {
            working = false
        }
    }

    /// Call when a backup finishes. Waits until the colour cycle has had its minimum run.
    func finish(success: Bool) {
        working = false
        flash = success ? .success : .failure
        flashStart = max(Date(), workStart.addingTimeInterval(minimumWorkingTime))
        startTimer()
    }

    // MARK: Animation loop

    private func startTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 24.0, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)   // keeps animating while the panel is open
        timer = t
        tick()
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    @objc private func tick() {
        let now = Date()

        if working || (flash != nil && now < flashStart) {
            drawWorking(at: now)
            return
        }

        guard let flash = flash else {
            stopTimer()
            render()
            return
        }

        let elapsed = now.timeIntervalSince(flashStart)
        let named: NSColor = flash == .success ? .systemGreen : .systemRed
        let flashColor = named.usingColorSpace(.sRGB) ?? named

        if elapsed < holdTime {
            show(Self.drawSquares([flashColor], tick: flash == .success), template: false)
        } else if elapsed < holdTime + fadeTime {
            let fraction = CGFloat((elapsed - holdTime) / fadeTime)
            let color = flashColor.blended(withFraction: fraction, of: menuBarForeground) ?? menuBarForeground
            show(Self.drawSquares([color], tick: flash == .success && fraction < 0.5), template: false)
        } else {
            self.flash = nil
            stopTimer()
            render()
        }
    }

    private func drawWorking(at now: Date) {
        let t = now.timeIntervalSinceReferenceDate
        let hue = CGFloat((t / 1.8).truncatingRemainder(dividingBy: 1))
        // Red, green and blue, one per square, rotating through the spectrum.
        let colors = (0..<3).map { i in
            NSColor(calibratedHue: (hue + CGFloat(i) / 3).truncatingRemainder(dividingBy: 1),
                    saturation: 0.9, brightness: 1, alpha: 1)
        }
        show(Self.drawSquares(colors, tick: false), template: false)
        button?.appearsDisabled = false
        button?.title = ""
        button?.imagePosition = .imageOnly
    }

    /// The resting icon for the current base state.
    private func render() {
        guard let button = button else { return }
        show(Self.drawSquares([.black], tick: false), template: true)
        switch base {
        case .normal:
            button.appearsDisabled = false
            button.title = ""
            button.imagePosition = .imageOnly
        case .dimmed:
            button.appearsDisabled = true
            button.title = ""
            button.imagePosition = .imageOnly
        case .badge(let text):
            button.appearsDisabled = false
            button.title = text
            button.imagePosition = .imageLeading
        }
    }

    private func show(_ image: NSImage, template: Bool) {
        image.isTemplate = template
        button?.image = image
    }

    private var menuBarForeground: NSColor {
        let dark = button?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let color: NSColor = dark ? .white : .black
        return color.usingColorSpace(.sRGB) ?? color
    }

    // MARK: Drawing

    /// Three stacked squares (back, middle, front), each with a small gap cut around the one in front.
    static func drawSquares(_ colors: [NSColor], tick: Bool) -> NSImage {
        let size = NSSize(width: 20, height: 17)
        return NSImage(size: size, flipped: false) { _ in
            let side: CGFloat = 8.2
            let rects = [NSRect(x: 1.5, y: 7.3, width: side, height: side),
                         NSRect(x: 5.5, y: 3.9, width: side, height: side),
                         NSRect(x: 9.5, y: 0.5, width: side, height: side)]
            for (index, rect) in rects.enumerated() {
                if index > 0 {
                    NSGraphicsContext.current?.compositingOperation = .clear
                    NSBezierPath(roundedRect: rect.insetBy(dx: -1.1, dy: -1.1), xRadius: 2.8, yRadius: 2.8).fill()
                    NSGraphicsContext.current?.compositingOperation = .sourceOver
                }
                colors[min(index, colors.count - 1)].setFill()
                NSBezierPath(roundedRect: rect, xRadius: 1.8, yRadius: 1.8).fill()
            }

            if tick {
                // Tick cut out of the front square.
                let front = rects[2]
                let check = NSBezierPath()
                check.move(to: NSPoint(x: front.minX + 1.8, y: front.minY + 4.3))
                check.line(to: NSPoint(x: front.minX + 3.5, y: front.minY + 2.4))
                check.line(to: NSPoint(x: front.minX + 6.5, y: front.minY + 6.1))
                check.lineWidth = 1.4
                check.lineCapStyle = .round
                check.lineJoinStyle = .round
                NSGraphicsContext.current?.compositingOperation = .clear
                check.stroke()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
            }
            return true
        }
    }
}
