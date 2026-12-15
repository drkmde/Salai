import AppKit

/// Draws and animates the menu bar icon: two overlapping squares.
///
/// - Normal: plain menu bar icon (white in a dark menu bar, black in a light one).
/// - Working: the two squares cycle through red, green and blue.
/// - Done: both go green with a tick, hold, then fade back to normal.
/// - Failed: both go red, then settle to normal with a "!" beside them.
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
            show(Self.drawSquares(back: flashColor, front: flashColor, tick: flash == .success), template: false)
        } else if elapsed < holdTime + fadeTime {
            let fraction = CGFloat((elapsed - holdTime) / fadeTime)
            let color = flashColor.blended(withFraction: fraction, of: menuBarForeground) ?? menuBarForeground
            show(Self.drawSquares(back: color, front: color, tick: flash == .success && fraction < 0.5), template: false)
        } else {
            self.flash = nil
            stopTimer()
            render()
        }
    }

    private func drawWorking(at now: Date) {
        let t = now.timeIntervalSinceReferenceDate
        let hue = CGFloat((t / 1.8).truncatingRemainder(dividingBy: 1))
        let back = NSColor(calibratedHue: hue, saturation: 0.85, brightness: 1, alpha: 1)
        let front = NSColor(calibratedHue: (hue + 1.0 / 3.0).truncatingRemainder(dividingBy: 1),
                            saturation: 0.85, brightness: 1, alpha: 1)
        show(Self.drawSquares(back: back, front: front, tick: false), template: false)
        button?.appearsDisabled = false
        button?.title = ""
        button?.imagePosition = .imageOnly
    }

    /// The resting icon for the current base state.
    private func render() {
        guard let button = button else { return }
        show(Self.drawSquares(back: .black, front: .black, tick: false), template: true)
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

    /// Back square outlined, front square solid with a small gap cut around it.
    static func drawSquares(back: NSColor, front: NSColor, tick: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 16)
        return NSImage(size: size, flipped: false) { _ in
            let side: CGFloat = 9.5
            let backRect = NSRect(x: 1.5, y: 5.0, width: side, height: side)
            let frontRect = NSRect(x: 6.8, y: 0.6, width: side, height: side)

            let backPath = NSBezierPath(roundedRect: backRect, xRadius: 2.2, yRadius: 2.2)
            backPath.lineWidth = 1.6
            back.setStroke()
            backPath.stroke()

            // Cut a gap around the front square so the two read as separate shapes.
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(roundedRect: frontRect.insetBy(dx: -1.3, dy: -1.3), xRadius: 3.2, yRadius: 3.2).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver

            front.setFill()
            NSBezierPath(roundedRect: frontRect, xRadius: 2.2, yRadius: 2.2).fill()

            if tick {
                // Tick cut out of the front square.
                let check = NSBezierPath()
                check.move(to: NSPoint(x: frontRect.minX + 2.2, y: frontRect.minY + 4.9))
                check.line(to: NSPoint(x: frontRect.minX + 4.2, y: frontRect.minY + 2.7))
                check.line(to: NSPoint(x: frontRect.minX + 7.5, y: frontRect.minY + 7.0))
                check.lineWidth = 1.5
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
