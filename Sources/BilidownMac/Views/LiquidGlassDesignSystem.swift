import AppKit
import SwiftUI

// MARK: - Converged Geometry Tokens (Liquid-Glass-Design-Spec tokens.json)

enum BDLGRadius {
    static let xs: CGFloat = 8
    static let sm: CGFloat = 10
    static let md: CGFloat = 12
    static let lg: CGFloat = 14
    static let xl: CGFloat = 16
    static let xxxxl: CGFloat = 26
}

enum BDLGControlHeight {
    static let sm: CGFloat = 28
    static let md: CGFloat = 36
}

// MARK: - Adaptive Frosted-to-Clear Feathered Gradient (liquid-glass.md §2.4 curve)

struct FrostedFeatherParameters {
    /// Normal frosted veil opacity at the start edge (not pure black; adapts to light/dark scheme)
    var startOpacityLight: Double = 0.54
    var floorOpacityLight: Double = 0.04
    var startOpacityDark: Double = 0.44
    var floorOpacityDark: Double = 0.04
    var anchorLength: Double = 0.16
    var featherLength: Double = 0.68
    var curvePower: Double = 1.55
    var sampleCount: Int = 28

    func gradientStops(for colorScheme: ColorScheme) -> [Gradient.Stop] {
        let baseColor = colorScheme == .dark ? Color(white: 0.14) : Color.white
        let startOpacity = colorScheme == .dark ? startOpacityDark : startOpacityLight
        let floorOpacity = colorScheme == .dark ? floorOpacityDark : floorOpacityLight

        let clampedAnchor = min(max(anchorLength, 0), 1)
        let clampedFeather = min(max(featherLength, 0.001), max(0.001, 1 - clampedAnchor))
        let endLocation = min(1.0, clampedAnchor + clampedFeather)

        var stops: [Gradient.Stop] = [
            Gradient.Stop(color: baseColor.opacity(startOpacity), location: 0.0)
        ]

        if clampedAnchor > 0 {
            stops.append(
                Gradient.Stop(color: baseColor.opacity(startOpacity), location: clampedAnchor)
            )
        }

        let steps = max(8, sampleCount)
        for i in 1...steps {
            let t = Double(i) / Double(steps)
            // Hermite smoothstep + power decay for banding-free feathered transition
            let smooth = t * t * (3.0 - 2.0 * t)
            let decayed = pow(1.0 - smooth, curvePower)
            let opacity = floorOpacity + (startOpacity - floorOpacity) * decayed
            let location = clampedAnchor + clampedFeather * t
            stops.append(Gradient.Stop(color: baseColor.opacity(opacity), location: location))
        }

        if endLocation < 1.0 {
            stops.append(Gradient.Stop(color: baseColor.opacity(floorOpacity), location: 1.0))
        }

        return stops
    }
}

// MARK: - Whole-Window Frosted Liquid Glass Shell (Native .regular Glass + Feathered Veil)

struct FrostedLiquidGlassWindowShell: ViewModifier {
    let cornerRadius: CGFloat
    let feather: FrostedFeatherParameters

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        ZStack {
            glassBackdrop(shape: shape)

            if !reduceTransparency {
                // Smooth feathered frosted gradient: upper/leading feels normal frosted, lower/trailing opens into clear glass
                LinearGradient(
                    stops: feather.gradientStops(for: colorScheme),
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .clipShape(shape)
                .allowsHitTesting(false)
            }

            content
        }
        .clipShape(shape)
        .overlay {
            let strokeColor: Color = {
                if contrast == .increased {
                    return Color.primary.opacity(0.32)
                }
                return colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.55)
            }()
            shape.strokeBorder(strokeColor, lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func glassBackdrop(shape: RoundedRectangle) -> some View {
        if reduceTransparency {
            shape.fill(Color(nsColor: .windowBackgroundColor))
        } else if #available(macOS 26.0, *) {
            // Native macOS 26 frosted Liquid Glass (.regular) over transparent window
            Color.clear
                .glassEffect(.regular, in: shape)
        } else {
            shape.fill(.regularMaterial)
        }
    }
}

extension View {
    func frostedLiquidGlassWindowShell(
        cornerRadius: CGFloat = BDLGRadius.xxxxl,
        feather: FrostedFeatherParameters = FrostedFeatherParameters()
    ) -> some View {
        modifier(FrostedLiquidGlassWindowShell(cornerRadius: cornerRadius, feather: feather))
    }
}

// MARK: - Single-Layer Adaptive Frosted Panel (No Glass-on-Glass)

struct FrostedInsetPanel<Content: View>: View {
    let cornerRadius: CGFloat
    let moreTransparent: Bool
    let content: Content

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    init(cornerRadius: CGFloat = BDLGRadius.xl, moreTransparent: Bool = false, @ViewBuilder content: () -> Content) {
        self.cornerRadius = cornerRadius
        self.moreTransparent = moreTransparent
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let fillColor: Color = {
            if reduceTransparency {
                return colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05)
            }
            if colorScheme == .dark {
                return Color.white.opacity(moreTransparent ? 0.05 : 0.08)
            } else {
                return Color.white.opacity(moreTransparent ? 0.24 : 0.44)
            }
        }()

        let strokeColor: Color = {
            if contrast == .increased {
                return Color.primary.opacity(0.28)
            }
            return colorScheme == .dark ? Color.white.opacity(0.12) : Color.white.opacity(0.58)
        }()

        content
            .background(shape.fill(fillColor))
            .overlay {
                shape.strokeBorder(strokeColor, lineWidth: 0.5)
            }
    }
}

// MARK: - Clean Adaptive Controls (No Nested Glass Artifacts)

struct FrostedPrimaryButton: View {
    let title: String
    let systemImage: String
    let isDisabled: Bool
    let action: () -> Void

    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: BDLGRadius.sm, style: .continuous)

        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .semibold))
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
            }
            .foregroundStyle(isDisabled ? Color.primary.opacity(0.42) : Color.white)
            .padding(.horizontal, 16)
            .frame(height: BDLGControlHeight.md)
            .background {
                if isDisabled {
                    shape.fill(colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.07))
                } else {
                    shape.fill(Color.accentColor.opacity(isHovering ? 1.0 : 0.90))
                }
            }
            .overlay {
                shape.strokeBorder(
                    isDisabled
                        ? Color.primary.opacity(0.10)
                        : Color.white.opacity(0.24),
                    lineWidth: 0.5
                )
            }
            .contentShape(shape)
        }
        .buttonStyle(FrostedPressStyle(isHovering: isHovering, isDisabled: isDisabled, reduceMotion: reduceMotion))
        .disabled(isDisabled)
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                isHovering = hovering
            }
        }
    }
}

struct FrostedSecondaryButton: View {
    let title: String
    let action: () -> Void

    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: BDLGRadius.xs, style: .continuous)
        let fill: Color = {
            if colorScheme == .dark {
                return Color.white.opacity(isHovering ? 0.16 : 0.10)
            } else {
                return Color.white.opacity(isHovering ? 0.72 : 0.52)
            }
        }()

        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 12)
                .frame(height: BDLGControlHeight.sm)
                .background(shape.fill(fill))
                .overlay {
                    shape.strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10),
                        lineWidth: 0.5
                    )
                }
                .contentShape(shape)
        }
        .buttonStyle(FrostedPressStyle(isHovering: isHovering, isDisabled: false, reduceMotion: reduceMotion))
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                isHovering = hovering
            }
        }
    }
}

private struct FrostedPressStyle: ButtonStyle {
    let isHovering: Bool
    let isDisabled: Bool
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        let scale: CGFloat = {
            if reduceMotion || isDisabled { return 1.0 }
            if configuration.isPressed { return 0.985 }
            if isHovering { return 1.01 }
            return 1.0
        }()

        return configuration.label
            .opacity(configuration.isPressed ? 0.85 : 1.0)
            .scaleEffect(scale)
            .animation(
                reduceMotion ? nil : .easeOut(duration: configuration.isPressed ? 0.08 : 0.14),
                value: configuration.isPressed
            )
    }
}

// MARK: - System-Level Draggable Liquid Glass Segmented Control

struct FrostedSegmentedControl<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var isDragging = false
    @State private var grabOffset: CGFloat? = nil
    @State private var rawThumbX: CGFloat = 0
    @State private var stretchX: CGFloat = 0
    @State private var lastPointerX: CGFloat? = nil
    @State private var lastSnappedIndex: Int = -1

    private let trackPadding: CGFloat = 3
    private let thumbHeight: CGFloat = 26

    private var selectedIndex: Int {
        options.firstIndex(of: selection) ?? 0
    }

    var body: some View {
        GeometryReader { geo in
            let count = max(1, options.count)
            let innerWidth = max(1, geo.size.width - trackPadding * 2)
            let segmentWidth = innerWidth / CGFloat(count)
            let maxX = innerWidth - segmentWidth
            let restingX = CGFloat(selectedIndex) * segmentWidth
            let displayedX = isDragging ? rawThumbX : restingX

            ZStack(alignment: .leading) {
                // Track capsule
                Capsule(style: .continuous)
                    .fill(colorScheme == .dark ? Color.black.opacity(0.22) : Color.black.opacity(0.06))
                    .overlay {
                        Capsule(style: .continuous)
                            .strokeBorder(
                                colorScheme == .dark ? Color.white.opacity(0.10) : Color.white.opacity(0.48),
                                lineWidth: 0.5
                            )
                    }

                // Resting frosted pill behind labels (cross-fades seamlessly with the active glass lens)
                Capsule(style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.20) : Color.white.opacity(0.88))
                    .overlay {
                        Capsule(style: .continuous)
                            .strokeBorder(
                                colorScheme == .dark ? Color.white.opacity(0.18) : Color.white.opacity(0.85),
                                lineWidth: 0.5
                            )
                    }
                    .shadow(
                        color: Color.black.opacity(colorScheme == .dark ? 0.18 : 0.08),
                        radius: 3,
                        y: 1
                    )
                    .frame(width: segmentWidth, height: thumbHeight)
                    .offset(x: trackPadding + displayedX)
                    .opacity(isDragging && !reduceTransparency ? 0.0 : 1.0)
                    .animation(
                        reduceMotion
                            ? nil
                            : (isDragging
                                ? .interactiveSpring(response: 0.16, dampingFraction: 0.84)
                                : .spring(response: 0.34, dampingFraction: 0.78)),
                        value: displayedX
                    )
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isDragging)

                // Segment labels
                HStack(spacing: 0) {
                    ForEach(Array(options.enumerated()), id: \.element) { index, option in
                        let isSelected = index == selectedIndex
                        Text(label(option))
                            .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? .primary : .secondary)
                            .lineLimit(1)
                            .frame(width: segmentWidth, height: thumbHeight)
                            .scaleEffect(
                                !reduceMotion && isDragging && isSelected ? 1.04 : 1.0
                            )
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isSelected)
                    }
                }
                .padding(.horizontal, trackPadding)
                .allowsHitTesting(false)

                // Elevated macOS 26 native Liquid Glass lens during press/drag
                if isDragging {
                    activeGlassLens(segmentWidth: segmentWidth)
                        .offset(x: trackPadding + displayedX)
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .scale(scale: 0.94).combined(with: .opacity)
                        )
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Capsule(style: .continuous))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let localX = value.location.x - trackPadding

                        if !isDragging {
                            // If pointer starts inside current thumb, preserve grab offset so it never jumps
                            if localX >= restingX && localX <= restingX + segmentWidth {
                                grabOffset = localX - restingX
                                rawThumbX = restingX
                            } else {
                                grabOffset = segmentWidth / 2
                                let targetX = min(max(0, localX - segmentWidth / 2), maxX)
                                rawThumbX = targetX
                            }
                            lastPointerX = localX
                            lastSnappedIndex = selectedIndex
                            withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.72)) {
                                isDragging = true
                            }
                        }

                        let offset = grabOffset ?? (segmentWidth / 2)
                        let unclampedX = localX - offset

                        // Rubber-band edge damping at both ends
                        let dampedX: CGFloat
                        if unclampedX < 0 {
                            dampedX = unclampedX * 0.22
                        } else if unclampedX > maxX {
                            dampedX = maxX + (unclampedX - maxX) * 0.22
                        } else {
                            dampedX = unclampedX
                        }

                        // Subtle velocity-driven liquid stretch
                        let deltaX = localX - (lastPointerX ?? localX)
                        lastPointerX = localX
                        let targetStretch = min(0.08, abs(deltaX) * 0.005)

                        withAnimation(reduceMotion ? nil : .interactiveSpring(response: 0.14, dampingFraction: 0.84)) {
                            rawThumbX = dampedX
                            stretchX = targetStretch
                        }

                        let clampedForIndex = min(max(0, unclampedX), maxX)
                        let nearest = min(max(0, Int(round(clampedForIndex / segmentWidth))), count - 1)
                        if nearest != lastSnappedIndex {
                            lastSnappedIndex = nearest
                            selection = options[nearest]
                            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                        }
                    }
                    .onEnded { value in
                        let localX = value.location.x - trackPadding
                        let offset = grabOffset ?? (segmentWidth / 2)
                        let finalX = min(max(0, localX - offset), maxX)
                        let nearest = min(max(0, Int(round(finalX / segmentWidth))), count - 1)

                        if nearest != selectedIndex {
                            selection = options[nearest]
                            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                        }

                        grabOffset = nil
                        lastPointerX = nil
                        withAnimation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.74)) {
                            stretchX = 0
                            isDragging = false
                        }
                    }
            )
        }
        .frame(height: thumbHeight + trackPadding * 2)
    }

    @ViewBuilder
    private func activeGlassLens(segmentWidth: CGFloat) -> some View {
        let lensShape = Capsule(style: .continuous)
        let scaleX: CGFloat = reduceMotion ? 1.0 : (1.06 + stretchX)
        let scaleY: CGFloat = reduceMotion ? 1.0 : 1.24

        Group {
            if reduceTransparency {
                lensShape
                    .fill(colorScheme == .dark ? Color.white.opacity(0.24) : Color.white.opacity(0.76))
            } else if #available(macOS 26.0, *) {
                Color.clear
                    .glassEffect(
                        .clear
                            .tint(colorScheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.18))
                            .interactive(true),
                        in: lensShape
                    )
            } else {
                lensShape
                    .fill(.ultraThinMaterial)
                    .overlay(lensShape.fill(Color.white.opacity(0.18)))
            }
        }
        .overlay {
            lensShape.strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(colorScheme == .dark ? 0.42 : 0.90),
                        Color.white.opacity(colorScheme == .dark ? 0.12 : 0.30)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.75
            )
        }
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.12),
            radius: 10,
            y: 4
        )
        .frame(width: segmentWidth, height: thumbHeight)
        .scaleEffect(x: scaleX, y: scaleY)
    }
}
