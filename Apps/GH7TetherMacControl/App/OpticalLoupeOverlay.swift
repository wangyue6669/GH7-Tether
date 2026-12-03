import SwiftUI

enum PeakingColor: String, Identifiable, CaseIterable {
    case red = "警示红", amber = "琥珀黄", blue = "电影蓝", green = "荧光绿", white = "白色"
    var id: Self { self }

    var rgba: SIMD4<Float> {
        switch self {
        case .green: return SIMD4(48, 209, 88, 255) / 255
        case .amber: return SIMD4(245, 184, 46, 255) / 255
        case .red: return SIMD4(255, 59, 48, 255) / 255
        case .blue: return SIMD4(45, 127, 249, 255) / 255
        case .white: return SIMD4(1, 1, 1, 1)
        }
    }

    var color: Color { Color(red: Double(rgba.x), green: Double(rgba.y), blue: Double(rgba.z)) }
}

extension View {
    func cinemaPeaking(_ color: PeakingColor?, texel: CGSize) -> some View {
        let rgba = (color ?? .green).rgba
        return layerEffect(ShaderLibrary.default.focusPeaking(
            .float4(rgba.x, rgba.y, rgba.z, 0.89), .float2(texel)
        ), maxSampleOffset: texel, isEnabled: color != nil)
    }
}

struct OpticalLoupeOverlay: View {
    let frame: CGImage
    let image: CGRect
    let point: CGPoint
    let peaking: PeakingColor?
    private let diameter: CGFloat = 144

    var body: some View {
        let zoom = CGFloat(CinemaOptics.loupeScale)
        let sourcePoint = CGPoint(x: point.x - image.minX, y: point.y - image.minY)
        let texel = CGSize(width: image.width / CGFloat(frame.width), height: image.height / CGFloat(frame.height))
        ZStack {
            Color.black
                .overlay(alignment: .topLeading) {
                    CinemaPreviewImage(frame: frame).equatable()
                        .frame(width: image.width, height: image.height)
                        .cinemaPeaking(peaking, texel: texel)
                        .scaleEffect(zoom, anchor: .topLeading)
                        .offset(x: diameter / 2 - sourcePoint.x * zoom, y: diameter / 2 - sourcePoint.y * zoom)
                }
                .clipShape(Circle())
            Circle().strokeBorder(LinearGradient(colors: [.white, .gray, .white.opacity(0.65), .black],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 3)
            Circle().inset(by: 4).strokeBorder(.black.opacity(0.79), lineWidth: 1)
            Canvas { context, size in
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                var cross = Path()
                cross.move(to: CGPoint(x: c.x - 8, y: c.y))
                cross.addLine(to: CGPoint(x: c.x + 8, y: c.y))
                cross.move(to: CGPoint(x: c.x, y: c.y - 8))
                cross.addLine(to: CGPoint(x: c.x, y: c.y + 8))
                context.stroke(cross, with: .color(CinemaColor.cinemaBlue), lineWidth: 0.7)
            }
            Text("2.5× MF").font(.cinemaMono)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .foregroundStyle(CinemaColor.cinemaBlue).background(.black.opacity(0.81), in: Capsule())
                .offset(y: 48)
        }
        .frame(width: diameter, height: diameter)
        .shadow(color: .black.opacity(0.55), radius: 12, y: 4)
        .position(point)
        .animation(nil, value: point)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
