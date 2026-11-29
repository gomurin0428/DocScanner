import CoreImage
import Foundation
import XCTest
@testable import DocScanner

/// DocumentImageProcessor のフィルタ・回転のテスト。
final class DocumentImageProcessorTests: XCTestCase {

    /// 対象プロセッサ。
    private let processor = DocumentImageProcessor()

    /// 各テストの前処理。
    /// - 入力: なし
    /// - 出力: なし
    /// - 処理: テストタイムアウトを 60 秒に設定する
    override func setUp() {
        super.setUp()
        executionTimeAllowance = 60
    }

    /// グレースケール適用後に R/G/B がほぼ等しくなることを検証する。
    /// - 入力: なし
    /// - 出力: なし
    /// - 処理: 単色画像へ grayscale を適用し複数ピクセルをサンプリングする
    func testGrayscaleProducesNeutralPixels() throws {
        let image = TestImageFactory.solid(UIColor(red: 0.8, green: 0.2, blue: 0.4, alpha: 1),
                                           size: CGSize(width: 64, height: 64))
        let result = try processor.apply(.grayscale, to: image)
        for (x, y) in [(8, 8), (32, 32), (56, 56)] {
            let color = try XCTUnwrap(TestImageFactory.pixelColor(of: result, x: x, y: y))
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.getRed(&r, green: &g, blue: &b, alpha: &a)
            XCTAssertEqual(r, g, accuracy: 0.05)
            XCTAssertEqual(g, b, accuracy: 0.05)
        }
    }

    func testShadingCorrectionKeepsLargeDarkFillDarkInSmallImages() throws {
        let size = CGSize(width: 200, height: 200)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor(white: 32.0 / 255.0, alpha: 1).setFill()
            context.fill(CGRect(x: 50, y: 50, width: 100, height: 100))
        }

        let corrected = try shadingCorrected(image)
        let center = colorComponents(try XCTUnwrap(TestImageFactory.pixelColor(of: corrected, x: 100, y: 100)))
        XCTAssertLessThan((center.red + center.green + center.blue) / 3, 0.2)
    }

    func testShadingCorrectionPreservesFaintColoredPrinting() throws {
        let size = CGSize(width: 512, height: 512)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            for y in 0..<Int(size.height) {
                let shadow = CGFloat(y) / size.height
                UIColor(red: 0.94 - 0.12 * shadow,
                        green: 0.80 - 0.12 * shadow,
                        blue: 0.66 - 0.10 * shadow,
                        alpha: 1).setFill()
                context.fill(CGRect(x: 0, y: CGFloat(y), width: size.width, height: 1))
            }
            UIColor(red: 0.74, green: 0.60, blue: 0.50, alpha: 1).setFill()
            context.fill(CGRect(x: 160, y: 252, width: 192, height: 8))
        }

        let corrected = try shadingCorrected(image)
        let sourceInk = colorComponents(try XCTUnwrap(TestImageFactory.pixelColor(of: image, x: 256, y: 256)))
        let correctedInk = colorComponents(try XCTUnwrap(TestImageFactory.pixelColor(of: corrected, x: 256, y: 256)))

        XCTAssertEqual(correctedInk.red / correctedInk.green, sourceInk.red / sourceInk.green, accuracy: 0.05)
        XCTAssertEqual(correctedInk.green / correctedInk.blue, sourceInk.green / sourceInk.blue, accuracy: 0.05)
        let paper = colorComponents(try XCTUnwrap(TestImageFactory.pixelColor(of: corrected, x: 64, y: 256)))
        XCTAssertGreaterThan(paper.blue - correctedInk.blue, 0.04)
    }

    func testShadingCorrectionKeepsSmoothShadowGradientMonotonic() throws {
        let width = 512, height = 96
        let size = CGSize(width: CGFloat(width), height: CGFloat(height))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            for x in 0..<width {
                let value = 0.02 + 0.55 * CGFloat(x) / CGFloat(width - 1)
                UIColor(white: value, alpha: 1).setFill()
                context.fill(CGRect(x: CGFloat(x), y: 0, width: 1, height: CGFloat(height)))
            }
        }

        let corrected = try shadingCorrected(image)
        let bitmap = try PageBitmap(XCTUnwrap(corrected.cgImage))
        let row = height / 2
        var previous = Int(bitmap.data[(row * width) * 4])
        for x in 1..<width {
            let current = Int(bitmap.data[(row * width + x) * 4])
            XCTAssertGreaterThanOrEqual(current, previous - 1, "x=\(x)")
            let source = 0.02 + 0.55 * CGFloat(x) / CGFloat(width - 1)
            if (0.06...0.42).contains(source) {
                XCTAssertLessThanOrEqual(current - previous, 12, "x=\(x)")
            }
            previous = current
        }
    }

    func testShadingHighlightShoulderIsContinuousAcrossUnityGain() throws {
        let width = 512, height = 96
        let size = CGSize(width: CGFloat(width), height: CGFloat(height))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let sourceImage = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(red: 1, green: 200.0 / 255, blue: 150.0 / 255, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let illuminationImage = UIGraphicsImageRenderer(size: size, format: format).image { context in
            for x in 0..<width {
                let value = 0.98 + 0.02 * CGFloat(x) / CGFloat(width - 1)
                UIColor(white: value, alpha: 1).setFill()
                context.fill(CGRect(x: CGFloat(x), y: 0, width: 1, height: CGFloat(height)))
            }
        }
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let source = CIImage(cgImage: try XCTUnwrap(sourceImage.cgImage), options: [.colorSpace: sRGB])
        let illumination = CIImage(cgImage: try XCTUnwrap(illuminationImage.cgImage), options: [.colorSpace: sRGB])
        let corrected = try ShadingCorrector.applyingCorrection(to: source, using: illumination)
        let correctedCGImage = try XCTUnwrap(ImageRendering.context.createCGImage(
            corrected, from: corrected.extent, format: .RGBA8, colorSpace: sRGB
        ))
        let sourcePixels = try PageBitmap(XCTUnwrap(sourceImage.cgImage)).data
        let resultPixels = try PageBitmap(correctedCGImage).data
        let row = 44
        let unityOffset = (row * width + width - 1) * 4
        for channel in 0..<3 {
            XCTAssertLessThanOrEqual(abs(Int(resultPixels[unityOffset + channel]) -
                                            Int(sourcePixels[unityOffset + channel])), 1)
        }
        for x in 1..<width {
            let offset = (row * width + x) * 4
            let previous = (row * width + x - 1) * 4
            for channel in 0..<3 {
                XCTAssertLessThanOrEqual(abs(Int(resultPixels[offset + channel]) -
                                                Int(resultPixels[previous + channel])), 2, "x=\(x)")
            }
        }
    }

    /// 白黒フィルタが輝度 0.75 の細線を保持しつつ大きな黒領域をくり抜かないことを検証する。
    /// - 入力: なし
    /// - 出力: なし
    /// - 処理: 白紙に 2px の水平/垂直細線（輝度 0.75）と 60x60 の黒塊を描いた
    ///   800x600 画像へ blackAndWhite を適用し、細線上の最小輝度 < 0.5、
    ///   黒塊中心 < 0.1、余白 > 0.95 を検査する。
    ///   旧実装（グローバル閾値 0.88）では 0.75 の細線が白へ潰れて消える回帰テスト
    func testBlackAndWhiteKeepsFaintThinStrokes() throws {
        let size = CGSize(width: 800, height: 600)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            // 実写の細いハイフン・漢字の横画を模した薄い細線（輝度 0.75、2px）
            UIColor(white: 0.75, alpha: 1).setFill()
            ctx.fill(CGRect(x: 100, y: 300, width: 600, height: 2))
            ctx.fill(CGRect(x: 500, y: 100, width: 2, height: 400))
            // 大きな黒領域（くり抜き防止の確認用）
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 50, y: 50, width: 60, height: 60))
        }
        let result = try processor.apply(.blackAndWhite, to: image)
        // 水平細線: 線上のどこかが黒く残る（最小輝度 < 0.5）
        var minH: CGFloat = 1
        for x in stride(from: 120, to: 460, by: 20) {
            minH = min(minH, brightness(of: result, fx: CGFloat(x) / 800, fy: 301.0 / 600))
        }
        XCTAssertLessThan(minH, 0.5, "horizontal faint line vanished")
        // 垂直細線: 交差部を避けてサンプリング
        var minV: CGFloat = 1
        for y in stride(from: 120, to: 280, by: 20) {
            minV = min(minV, brightness(of: result, fx: 501.0 / 800, fy: CGFloat(y) / 600))
        }
        XCTAssertLessThan(minV, 0.5, "vertical faint line vanished")
        // 黒塊中心は黒のまま（適応側のくり抜きが出ないこと）
        XCTAssertLessThan(brightness(of: result, fx: 80.0 / 800, fy: 80.0 / 600), 0.1,
                          "solid black block hollowed out")
        // 余白は白
        XCTAssertGreaterThan(brightness(of: result, fx: 750.0 / 800, fy: 550.0 / 600), 0.95,
                             "blank paper not white")
    }

    func testBlackAndWhiteRetainsFaintPinkStrokesOnWhiteAndYellow() throws {
        let size = CGSize(width: 240, height: 240)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let pink = UIColor(red: 0.80, green: 0.74, blue: 0.80, alpha: 1)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.82, green: 0.76, blue: 0.64, alpha: 1).setFill()
            context.fill(CGRect(x: 120, y: 0, width: 120, height: size.height))
            pink.setFill()
            context.fill(CGRect(x: 12, y: 70, width: 96, height: 3))
            context.fill(CGRect(x: 132, y: 170, width: 96, height: 3))
            ("STAMP" as NSString).draw(at: CGPoint(x: 15, y: 100), withAttributes: [
                .font: UIFont.systemFont(ofSize: 16), .foregroundColor: pink
            ])
            ("MAP" as NSString).draw(at: CGPoint(x: 135, y: 190), withAttributes: [
                .font: UIFont.systemFont(ofSize: 16), .foregroundColor: pink
            ])
            let road = UIBezierPath()
            road.move(to: CGPoint(x: 135, y: 226))
            road.addLine(to: CGPoint(x: 228, y: 210))
            road.lineWidth = 3
            pink.setStroke()
            road.stroke()
        }

        let result = try processor.apply(.blackAndWhite, to: image)
        let pixels = try PageBitmap(XCTUnwrap(result.cgImage))
        func darkPixels(in rect: CGRect) -> Int {
            var count = 0
            for y in Int(rect.minY)..<Int(rect.maxY) {
                for x in Int(rect.minX)..<Int(rect.maxX) where pixels.luminance(atX: Double(x), y: Double(y)) < 220 {
                    count += 1
                }
            }
            return count
        }

        XCTAssertLessThan(brightness(of: result, fx: 0.25, fy: 0.30), 0.8,
                          "faint pink stroke on white disappeared")
        XCTAssertLessThan(brightness(of: result, fx: 0.75, fy: 0.71), 0.8,
                          "faint pink stroke on yellow disappeared")
        XCTAssertGreaterThan(darkPixels(in: CGRect(x: 10, y: 95, width: 95, height: 30)), 20,
                             "faint pink label on white disappeared")
        XCTAssertGreaterThan(darkPixels(in: CGRect(x: 130, y: 185, width: 90, height: 30)), 12,
                             "faint pink map label on yellow disappeared")
        XCTAssertLessThan(brightness(of: result, fx: 0.69, fy: 0.92), 0.8,
                          "faint map road was lost")
        XCTAssertGreaterThan(brightness(of: result, fx: 0.25, fy: 0.5), 0.95,
                             "white paper was darkened")
        XCTAssertGreaterThan(brightness(of: result, fx: 0.75, fy: 0.5), 0.95,
                             "yellow paper field was darkened")
    }

    func testBlackAndWhiteKeepsThinInkLegibleOnChromaticPaperTexture() throws {
        let size = CGSize(width: 240, height: 240)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let pink = UIColor(red: 0.80, green: 0.74, blue: 0.80, alpha: 1)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            for y in stride(from: 0, to: 240, by: 8) {
                for x in stride(from: 0, to: 240, by: 8) {
                    let texture = CGFloat(0.012 * (sin(Double(x) * 0.71) + cos(Double(y) * 0.63)))
                    UIColor(red: 0.94 + texture, green: 0.94 - texture * 0.5,
                            blue: 0.94 - texture * 0.5, alpha: 1).setFill()
                    context.fill(CGRect(x: CGFloat(x), y: CGFloat(y), width: 8, height: 8))
                }
            }
            let canvas = context.cgContext
            canvas.setLineWidth(2)
            canvas.setStrokeColor(pink.cgColor)
            canvas.move(to: CGPoint(x: 20, y: 64))
            canvas.addLine(to: CGPoint(x: 220, y: 64))
            canvas.strokePath()
            ("FINE" as NSString).draw(at: CGPoint(x: 38, y: 100), withAttributes: [
                .font: UIFont.systemFont(ofSize: 20), .foregroundColor: pink
            ])
            canvas.setLineWidth(3)
            canvas.setStrokeColor(UIColor(white: 0.72, alpha: 1).cgColor)
            canvas.move(to: CGPoint(x: 20, y: 165))
            canvas.addLine(to: CGPoint(x: 220, y: 165))
            canvas.strokePath()
        }

        let result = try processor.apply(.blackAndWhite, to: image)
        let pixels = try PageBitmap(XCTUnwrap(result.cgImage))
        func meanLuminance(x: Range<Int>, y: Range<Int>) -> Double {
            let values = y.flatMap { row in x.map { pixels.luminance(atX: Double($0), y: Double(row)) } }
            return values.reduce(0, +) / Double(values.count)
        }
        let paperSamples = (20..<50).flatMap { row in
            (20..<220).map { pixels.luminance(atX: Double($0), y: Double(row)) }
        }
        let paperMean = meanLuminance(x: 20..<220, y: 20..<50)
        let lineMean = meanLuminance(x: 30..<210, y: 63..<66)
        let labelMean = meanLuminance(x: 25..<120, y: 96..<128)
        let labelPaperMean = meanLuminance(x: 25..<120, y: 132..<156)
        let road = (30..<210).map { pixels.luminance(atX: Double($0), y: 165) }
        let roadMean = road.reduce(0, +) / Double(road.count)
        let pinkSource = colorComponents(pink)
        let pinkSourceLuma = 0.299 * Double(pinkSource.red)
            + 0.587 * Double(pinkSource.green) + 0.114 * Double(pinkSource.blue)
        let paperSourceLuma = 0.299 * 0.94 + 0.587 * 0.94 + 0.114 * 0.94
        let labelContrast = labelPaperMean - labelMean
        let stageMeans = try blackAndWhiteStageMeans(
            for: image, labelX: 25..<120, labelY: 96..<128,
            paperX: 25..<120, paperY: 132..<156
        )
        let stageDetails = stageMeans.map {
            String(format: "%@ label=%.1f paper=%.1f contrast=%.1f",
                   $0.name, $0.label, $0.paper, $0.paper - $0.label)
        }.joined(separator: ";")
        let details = String(format: "background=warm paper texture baseRGB=(0.940,0.940,0.940) textureAmplitude=0.018 sourceLuma=%.3f inkRGB=(%.3f,%.3f,%.3f) inkLuma=%.3f outputPaperMean=%.1f paperMin=%.1f lineMean=%.1f labelMean=%.1f labelPaperMean=%.1f labelContrast=%.1f roadMean=%.1f stages=[%@]",
            paperSourceLuma, Double(pinkSource.red), Double(pinkSource.green), Double(pinkSource.blue),
            pinkSourceLuma, paperMean, paperSamples.min() ?? 0, lineMean, labelMean, labelPaperMean,
            labelContrast, roadMean, stageDetails)

        XCTAssertGreaterThan(paperMean, 230, "low-amplitude paper color texture became dark noise: \(details)")
        XCTAssertGreaterThan(paperSamples.min() ?? 0, 220, "paper texture produced dark chromatic blobs: \(details)")
        XCTAssertGreaterThan(lineMean, 55, "pink ink collapsed to black blobs: \(details)")
        XCTAssertGreaterThan(paperMean - lineMean, 35, "thin pink glyph lost contrast: \(details)")
        XCTAssertGreaterThan(labelContrast, 12, "faint text is not legible against paper: \(details)")
        XCTAssertGreaterThan(roadMean, 20, "gray road became a black blob: \(details)")
        XCTAssertLessThan(roadMean, 190, "gray road disappeared: \(details)")
        XCTAssertLessThan((road.max() ?? 0) - (road.min() ?? 0), 24, "gray road became mottled: \(details)")
    }

    func testBrightPaperStrokeGuardBoostsNarrowInkButNotTextureOrDarkPaper() throws {
        let size = CGSize(width: 32, height: 24)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let fixture = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let panels: [(CGFloat, CGFloat)] = [(0, 0.94), (12, 0.50)]
            for (y, paper) in panels {
                UIColor(white: paper, alpha: 1).setFill()
                context.fill(CGRect(x: 0, y: y, width: 32, height: 12))
                UIColor(white: paper - 0.02, alpha: 1).setFill()
                context.fill(CGRect(x: 6, y: y, width: 1, height: 12))
                UIColor(white: paper - 0.12, alpha: 1).setFill()
                context.fill(CGRect(x: 16, y: y, width: 2, height: 12))
            }
        }
        let source = CIImage(cgImage: try XCTUnwrap(fixture.cgImage))
        let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: source.extent)
        let guarded = try ShadingCorrector.preserveDarkStrokesOnBrightPaper(white, source: source, radius: 2)
        let result = try XCTUnwrap(ImageRendering.context.createCGImage(guarded, from: source.extent))
        let pixels = try PageBitmap(result)
        XCTAssertLessThan(pixels.luminance(atX: 16, y: 6), 100)
        XCTAssertGreaterThan(pixels.luminance(atX: 6, y: 6), 245)
        XCTAssertGreaterThan(pixels.luminance(atX: 16, y: 18), 245)
    }

    func testBlackAndWhiteDoesNotWidenDarkStrokesOrDarkenTheirShoulders() throws {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: CGSize(width: 520, height: 80), format: format).image { context in
            UIColor(white: 0.94, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 520, height: 80))
            let bands: [(CGFloat, CGFloat)] = [(7, 0.90), (5, 0.84), (3, 0.08)]
            for (width, tone) in bands {
                UIColor(white: tone, alpha: 1).setFill()
                context.fill(CGRect(x: 48 - (width - 1) / 2, y: 12, width: width, height: 56))
            }
        }
        let stages = try blackAndWhiteStages(for: image, includeStrokeRecovery: false)
        let baseline = try XCTUnwrap(stages.last?.image)
        let control = try PageBitmap(XCTUnwrap(
            ImageRendering.context.createCGImage(baseline, from: baseline.extent, format: .RGBA8,
                                                  colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        ))
        let output = try processor.apply(.blackAndWhite, to: image)
        let candidate = try PageBitmap(XCTUnwrap(output.cgImage))
        func profile(_ bitmap: PageBitmap) -> [Double] {
            (45...51).map { x in
                (32..<48).reduce(0.0) { $0 + bitmap.luminance(atX: Double(x), y: Double($1)) } / 16
            }
        }
        let before = profile(control)
        let after = profile(candidate)
        let details = "control=\(before), candidate=\(after)"
        func darkWidth(_ profile: [Double]) -> Int { profile.filter { $0 < 150 }.count }
        XCTAssertGreaterThanOrEqual(darkWidth(before), 3, details)
        XCTAssertEqual(darkWidth(after), darkWidth(before), "dark stroke width changed: \(details)")
        for shoulder in [0, 1, 5, 6] {
            XCTAssertEqual(after[shoulder], before[shoulder], accuracy: 2, "dark stroke halo: \(details)")
        }
    }

    func testBlackAndWhiteDoesNotAddHalosToCameraSoftenedInk() throws {
        let size = CGSize(width: 520, height: 220)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let fixture = UIGraphicsImageRenderer(size: size, format: format).image { context in
            for y in stride(from: 0, to: 220, by: 4) {
                for x in stride(from: 0, to: 520, by: 4) {
                    let texture = 0.008 * sin(Double(x) * 0.43) + 0.006 * cos(Double(y + 2 * x) * 0.79)
                    UIColor(white: 0.94 + texture, alpha: 1).setFill()
                    context.fill(CGRect(x: x, y: y, width: 4, height: 4))
                }
            }
            let canvas = context.cgContext
            let inks: [(CGFloat, CGFloat)] = [(1.7, 0.40), (2.0, 0.56), (2.5, 0.65), (3.7, 0.71)]
            for (row, ink) in inks.enumerated() {
                let y = CGFloat(21 + 48 * row)
                canvas.setLineWidth(ink.0)
                canvas.setLineCap(.round)
                canvas.setLineJoin(.round)
                canvas.setStrokeColor(UIColor(white: ink.1, alpha: 1).cgColor)
                for column in 0..<8 {
                    let x = CGFloat(37 + 43 * column) + CGFloat(column % 3) / 3
                    canvas.move(to: CGPoint(x: x, y: y + 29))
                    canvas.addLine(to: CGPoint(x: x, y: y))
                    canvas.addQuadCurve(to: CGPoint(x: x + 18, y: y + 15),
                                        control: CGPoint(x: x + 22, y: y - 3))
                    canvas.addLine(to: CGPoint(x: x + 1, y: y + 17))
                    canvas.strokePath()
                }
            }
        }
        let source = CIImage(cgImage: try XCTUnwrap(fixture.cgImage))
        let blurred = source.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [
            kCIInputRadiusKey: 1.6
        ]).cropped(to: source.extent)
        let raster = try XCTUnwrap(ImageRendering.context.createCGImage(blurred, from: source.extent))
        let jpeg = try XCTUnwrap(UIImage(cgImage: raster).jpegData(compressionQuality: 0.82))
        let photo = try XCTUnwrap(UIImage(data: jpeg))
        let baseline = try XCTUnwrap(blackAndWhiteStages(for: photo, includeStrokeRecovery: false).last?.image)
        let before = try PageBitmap(XCTUnwrap(
            ImageRendering.context.createCGImage(baseline, from: baseline.extent, format: .RGBA8,
                                                  colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        ))
        let after = try PageBitmap(XCTUnwrap(processor.apply(.blackAndWhite, to: photo).cgImage))
        var shoulders = 0
        var maxLoss = 0.0
        for y in 4..<(before.height - 4) {
            for x in 4..<(before.width - 4) {
                let luma = before.luminance(atX: Double(x), y: Double(y))
                guard luma > 150, (-2...2).contains(where: { dy in
                    (-2...2).contains(where: { dx in
                        dx * dx + dy * dy <= 4 &&
                            before.luminance(atX: Double(x + dx), y: Double(y + dy)) < 140
                    })
                }) else { continue }
                shoulders += 1
                maxLoss = max(maxLoss, luma - after.luminance(atX: Double(x), y: Double(y)))
            }
        }
        XCTAssertGreaterThan(shoulders, 100, "fixture did not produce enough established stroke edges")
        XCTAssertLessThanOrEqual(maxLoss, 2, "soft ink shoulders darkened by up to \(maxLoss) levels")
    }

    func testFaintStrokeRecoveryRejectsExtendedBlurSkirtButKeepsNearbyLine() throws {
        let width = 108, height = 86
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        let sigma = 3.45
        let weights = (-14...14).map { exp(-0.5 * pow(Double($0) / sigma, 2)) }
        let total = weights.reduce(0, +)
        func coverage(_ coordinate: Int, _ range: Range<Int>) -> Double {
            weights.enumerated().reduce(0.0) {
                $0 + (range.contains(coordinate + $1.offset - 14) ? $1.element : 0)
            } / total
        }
        let stem = (0..<width).map { coverage($0, 57..<64) }
        let foot = (0..<width).map { coverage($0, 64..<77) }
        let control = try XCTUnwrap(renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            UIColor(white: 0.2, alpha: 1).setFill()
            context.fill(CGRect(x: 58, y: 8, width: 5, height: 62))
            context.fill(CGRect(x: 63, y: 64, width: 12, height: 5))
        }.cgImage)
        let baseline = try PageBitmap(control)
        let output = CIImage(cgImage: control)
        func recover(withLine: Bool) throws -> PageBitmap {
            let source = try XCTUnwrap(renderer.image { context in
                for y in 0..<height {
                    let stemY = coverage(y, 8..<70), footY = coverage(y, 63..<70)
                    for x in 0..<width {
                        let glyph = stem[x] * stemY + foot[x] * footY
                        let luma = withLine && x == 68 && (19..<55).contains(y) ? 0.77 : 0.94 - 0.89 * glyph
                        UIColor(white: luma, alpha: 1).setFill()
                        context.fill(CGRect(x: x, y: y, width: 1, height: 1))
                    }
                }
            }.cgImage)
            let recovered = try ShadingCorrector.preserveDarkStrokesOnBrightPaper(
                output, source: CIImage(cgImage: source), radius: 20)
            return try PageBitmap(XCTUnwrap(ImageRendering.context.createCGImage(recovered, from: output.extent)))
        }

        let skirtOnly = try recover(withLine: false)
        var added = 0
        for y in 32..<46 {
            for x in 48...72 where !(58...62).contains(x) {
                let before = baseline.luminance(atX: Double(x), y: Double(y))
                let after = skirtOnly.luminance(atX: Double(x), y: Double(y))
                if before - after >= 16 { added += 1 }
            }
        }
        XCTAssertEqual(added, 0, "darkened blur-skirt pixels within 10 px of control ink")
        let withLine = try recover(withLine: true)
        XCTAssertGreaterThanOrEqual(baseline.luminance(atX: 68, y: 36) - withLine.luminance(atX: 68, y: 36), 32,
                                    "separate faint line six pixels from control ink was not recovered")
    }

    func testFaintStrokeRecoveryDoesNotDarkenSharpeningRings() throws {
        let width = 128, height = 64
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        let core = 60...62
        func blur(_ input: [Double], sigma: Double) -> [Double] {
            let radius = Int((3 * sigma).rounded())
            let offsets = -radius...radius
            let weights = offsets.map { exp(-0.5 * pow(Double($0) / sigma, 2)) }
            let total = weights.reduce(0, +)
            return input.indices.map { x in
                zip(offsets, weights).reduce(0.0) { sum, tap in
                    sum + tap.1 * input[max(0, min(width - 1, x + tap.0))]
                } / total
            }
        }
        let glyph = (0..<width).map { core.contains($0) ? 0.14 : 0.94 }
        var profile = blur(glyph, sigma: 0.7)
        // A crop across the middle of a dark glyph stem after two high-boost sharpening passes.
        for _ in 0..<2 {
            let lowPass = blur(profile, sigma: 2.5)
            profile = zip(profile, lowPass).map { pair in pair.0 + 2.5 * (pair.0 - pair.1) }
        }
        XCTAssertGreaterThan(profile[65], 0.97)
        XCTAssertLessThan(profile[69], 0.88)
        let source = try XCTUnwrap(renderer.image { context in
            for x in 0..<width {
                UIColor(white: max(0, min(1, profile[x])), alpha: 1).setFill()
                context.fill(CGRect(x: x, y: 0, width: 1, height: height))
            }
        }.cgImage)
        let control = try XCTUnwrap(renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            UIColor(white: 0.2, alpha: 1).setFill()
            context.fill(CGRect(x: 60, y: 0, width: 3, height: height))
        }.cgImage)
        let baseline = try PageBitmap(control)
        let output = CIImage(cgImage: control)
        let recovered = try ShadingCorrector.preserveDarkStrokesOnBrightPaper(
            output, source: CIImage(cgImage: source), radius: 12)
        let bitmap = try PageBitmap(XCTUnwrap(ImageRendering.context.createCGImage(recovered, from: output.extent)))
        var added = 0
        for y in 0..<height {
            for x in 48...74 where !core.contains(x) {
                if baseline.luminance(atX: Double(x), y: Double(y)) -
                    bitmap.luminance(atX: Double(x), y: Double(y)) >= 16 {
                    added += 1
                }
            }
        }
        XCTAssertEqual(added, 0, "darkened sharpening-ring pixels within 12 px of control ink")
    }

    func testFaintStrokeRecoveryDoesNotDarkenFlatNoisyPaperNearText() throws {
        let width = 128, height = 72
        let stem = 60...62
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        let control = try XCTUnwrap(renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            UIColor(white: 0.18, alpha: 1).setFill()
            context.fill(CGRect(x: 60, y: 0, width: 3, height: height))
        }.cgImage)
        let source = try XCTUnwrap(renderer.image { context in
            let texture = [-6, 0, 6, 0]
            for y in stride(from: 0, to: height, by: 12) {
                for x in 0..<width {
                    let distance = max(stem.lowerBound - x, x - stem.upperBound)
                    let falloff = min(5, max(0, distance - 16))
                    let luma = stem.contains(x) ? 46 : 214 + falloff + texture[(x + y / 12) % texture.count]
                    UIColor(white: Double(luma) / 255, alpha: 1).setFill()
                    context.fill(CGRect(x: x, y: y, width: 1, height: 12))
                }
            }
        }.cgImage)
        let output = CIImage(cgImage: control)
        let recovered = try ShadingCorrector.preserveDarkStrokesOnBrightPaper(
            output, source: CIImage(cgImage: source), radius: 20)
        let baseline = try PageBitmap(control)
        let result = try PageBitmap(XCTUnwrap(ImageRendering.context.createCGImage(recovered, from: output.extent)))
        var added = 0
        for y in 0..<height {
            for x in (stem.lowerBound - 12)...(stem.upperBound + 12) {
                if baseline.luminance(atX: Double(x), y: Double(y)) -
                    result.luminance(atX: Double(x), y: Double(y)) >= 16 {
                    added += 1
                }
            }
        }
        XCTAssertEqual(added, 0, "darkened paper-texture pixels within 12 px of control ink")
    }

    func testFaintNeutralMarksRecoverWithAndWithoutNearbyDarkText() throws {
        let size = CGSize(width: 128, height: 80)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        func draw(_ includeFaintMarks: Bool) throws -> CGImage {
            try XCTUnwrap(renderer.image { context in
                UIColor(white: includeFaintMarks ? 0.94 : 1, alpha: 1).setFill()
                context.fill(CGRect(origin: .zero, size: size))
                UIColor(white: 0.18, alpha: 1).setFill()
                context.fill(CGRect(x: 29, y: 8, width: 2, height: 64))
                guard includeFaintMarks else { return }
                UIColor(white: 0.79, alpha: 1).setFill()
                context.fill(CGRect(x: 36, y: 14, width: 1, height: 52))
                context.fill(CGRect(x: 64, y: 14, width: 1, height: 52))
                let canvas = context.cgContext
                canvas.setStrokeColor(UIColor(white: 0.80, alpha: 1).cgColor)
                canvas.setLineWidth(2)
                canvas.strokeEllipse(in: CGRect(x: 86, y: 23, width: 28, height: 34))
            }.cgImage)
        }
        let control = CIImage(cgImage: try draw(false))
        let result = try ShadingCorrector.preserveDarkStrokesOnBrightPaper(
            control, source: CIImage(cgImage: try draw(true)), radius: 12)
        let bitmap = try PageBitmap(XCTUnwrap(ImageRendering.context.createCGImage(result, from: control.extent)))
        for x in [36.0, 64.0] {
            XCTAssertLessThanOrEqual(bitmap.luminance(atX: x, y: 39), 223, "neutral pencil line at x=\(x)")
        }
        for (x, y) in [(86, 39), (113, 39), (99, 23), (99, 56)] {
            let core = ((y - 1)...(y + 1)).flatMap { row in
                ((x - 1)...(x + 1)).map { bitmap.luminance(atX: Double($0), y: Double(row)) }
            }
            XCTAssertLessThanOrEqual(try XCTUnwrap(core.min()), 223, "faded neutral stamp rim at (\(x), \(y))")
        }
        XCTAssertGreaterThanOrEqual(bitmap.luminance(atX: 100, y: 39), 250, "stamp center must stay white")
    }

    func testBlackAndWhiteKeepsNeutralThinInkLegibleOnPaperTexture() throws {
        let size = CGSize(width: 240, height: 240)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            for y in stride(from: 0, to: 240, by: 8) {
                for x in stride(from: 0, to: 240, by: 8) {
                    let texture = 0.012 * (sin(Double(x) * 0.71) + cos(Double(y) * 0.63))
                    UIColor(white: 0.94 - 0.1811 * texture, alpha: 1).setFill()
                    context.fill(CGRect(x: x, y: y, width: 8, height: 8))
                }
            }
            let canvas = context.cgContext
            let ink = UIColor(white: 0.765, alpha: 1)
            canvas.setLineWidth(2)
            canvas.setStrokeColor(ink.cgColor)
            canvas.move(to: CGPoint(x: 20, y: 64))
            canvas.addLine(to: CGPoint(x: 220, y: 64))
            canvas.strokePath()
            ("FINE" as NSString).draw(at: CGPoint(x: 38, y: 100), withAttributes: [
                .font: UIFont.systemFont(ofSize: 20), .foregroundColor: ink
            ])
            canvas.setLineWidth(3)
            canvas.setStrokeColor(UIColor(white: 0.72, alpha: 1).cgColor)
            canvas.move(to: CGPoint(x: 20, y: 165))
            canvas.addLine(to: CGPoint(x: 220, y: 165))
            canvas.strokePath()
        }
        let output = try processor.apply(.blackAndWhite, to: image)
        let pixels = try PageBitmap(XCTUnwrap(output.cgImage))
        func mean(_ rows: Range<Int>) -> Double {
            rows.reduce(0.0) { sum, row in
                sum + (25..<120).reduce(0.0) { $0 + pixels.luminance(atX: Double($1), y: Double(row)) }
            } / Double(95 * rows.count)
        }
        XCTAssertGreaterThan(mean(132..<156) - mean(96..<128), 12)
    }

    func testBlackAndWhitePreservesWhiteKnockoutTextOnNavy() throws {
        let size = CGSize(width: 240, height: 240)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIColor(red: 0.02, green: 0.05, blue: 0.20, alpha: 1).setFill()
            UIRectFill(CGRect(origin: .zero, size: size))
            ("WHITE" as NSString).draw(at: CGPoint(x: 34, y: 92), withAttributes: [
                .font: UIFont.systemFont(ofSize: 34), .foregroundColor: UIColor.white
            ])
        }

        let result = try processor.apply(.blackAndWhite, to: image)
        let pixels = try PageBitmap(XCTUnwrap(result.cgImage))
        var brightGlyphPixels = 0
        for y in 85..<135 {
            for x in 25..<220 where pixels.luminance(atX: Double(x), y: Double(y)) > 220 {
                brightGlyphPixels += 1
            }
        }

        XCTAssertGreaterThan(brightGlyphPixels, 100, "white knockout text on navy disappeared")
        XCTAssertLessThan(brightness(of: result, fx: 0.05, fy: 0.10), 0.15,
                          "navy field should remain dark")
    }

    func testBlackAndWhiteRetainsBrightYellowTextOnBlue() throws {
        let size = CGSize(width: 240, height: 300)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let blue = UIColor(red: 0.04, green: 0.09, blue: 0.45, alpha: 1)
        let yellow = UIColor(red: 1, green: 0.84, blue: 0.02, alpha: 1)
        let font = UIFont.systemFont(ofSize: 36)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: size.width, height: 150))
            UIColor(white: 0.68, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 150, width: size.width, height: 150))
            ("YELLOW" as NSString).draw(at: CGPoint(x: 22, y: 55), withAttributes: [
                .font: font, .foregroundColor: yellow
            ])
            ("YELLOW" as NSString).draw(at: CGPoint(x: 22, y: 185), withAttributes: [
                .font: font, .foregroundColor: yellow
            ])
        }
        let glyphMask = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            ("YELLOW" as NSString).draw(at: CGPoint(x: 22, y: 55), withAttributes: [
                .font: font, .foregroundColor: UIColor.white
            ])
            ("YELLOW" as NSString).draw(at: CGPoint(x: 22, y: 185), withAttributes: [
                .font: font, .foregroundColor: UIColor.white
            ])
        }

        let result = try processor.apply(.blackAndWhite, to: image)
        let pixels = try PageBitmap(XCTUnwrap(result.cgImage))
        let maskPixels = try PageBitmap(XCTUnwrap(glyphMask.cgImage))
        var blueGlyph = [Double](), grayGlyph = [Double]()
        var blueBackground = [Double](), grayBackground = [Double]()
        for y in 50..<110 {
            for x in 18..<225 where maskPixels.luminance(atX: Double(x), y: Double(y)) > 220 {
                blueGlyph.append(pixels.luminance(atX: Double(x), y: Double(y)))
            }
        }
        for y in 180..<240 {
            for x in 18..<225 where maskPixels.luminance(atX: Double(x), y: Double(y)) > 220 {
                grayGlyph.append(pixels.luminance(atX: Double(x), y: Double(y)))
            }
        }
        for y in 120..<145 {
            for x in 20..<220 {
                blueBackground.append(pixels.luminance(atX: Double(x), y: Double(y)))
            }
        }
        for y in 260..<285 {
            for x in 20..<220 {
                grayBackground.append(pixels.luminance(atX: Double(x), y: Double(y)))
            }
        }
        guard !blueGlyph.isEmpty, !grayGlyph.isEmpty else {
            XCTFail("yellow text mask contained no glyph pixels")
            return
        }
        let blueGlyphMean = blueGlyph.reduce(0, +) / Double(blueGlyph.count)
        let grayGlyphMean = grayGlyph.reduce(0, +) / Double(grayGlyph.count)
        let blueBackgroundMean = blueBackground.reduce(0, +) / Double(blueBackground.count)
        let grayBackgroundMean = grayBackground.reduce(0, +) / Double(grayBackground.count)

        XCTAssertGreaterThan(blueGlyph.count, 100)
        XCTAssertGreaterThan(grayGlyph.count, 100)
        XCTAssertGreaterThan(blueGlyphMean - blueBackgroundMean, 25,
                             "bright chromatic text merged into its dark blue field")
        XCTAssertLessThan(blueBackgroundMean, 40, "blue field should remain dark")
        XCTAssertGreaterThan(grayBackgroundMean - grayGlyphMean, 25,
                             "bright yellow text merged into the light paper field")
        XCTAssertGreaterThan(grayBackgroundMean, 200, "light paper should remain bright")
    }

    /// 陰影のある合成書類画像を生成する。
    /// - 入力: なし
    /// - 出力: 1200x1600 で上端白(1.0)→下端暗(0.45)の縦グラデーション紙に、
    ///   上下それぞれ黒い 20px バーを持つ UIImage
    /// - 処理: 行ごとの明るさで塗り、上部・下部に黒帯を描く
    private func makeShadedPaper() -> UIImage {
        let size = CGSize(width: 1200, height: 1600)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            for y in 0..<Int(size.height) {
                let brightness = 1.0 - 0.55 * (CGFloat(y) / size.height)
                UIColor(white: brightness, alpha: 1).setFill()
                ctx.fill(CGRect(x: 0, y: CGFloat(y), width: size.width, height: 1))
            }
            UIColor.black.setFill()
            // 文字を模した黒バー（上部・下部）
            ctx.fill(CGRect(x: 100, y: 100, width: 1000, height: 20))
            ctx.fill(CGRect(x: 100, y: 1480, width: 1000, height: 20))
        }
    }

    /// 画像内の割合位置の明度（RGB 平均）を返す。
    /// - 入力: image … 対象画像、fx / fy … 0〜1 の割合座標
    /// - 出力: 0〜1 の明度。取得失敗時は -1
    /// - 処理: pixelColor で 1px サンプリングして RGB 平均を計算する
    private func brightness(of image: UIImage, fx: CGFloat, fy: CGFloat) -> CGFloat {
        let pixel = TestImageFactory.pixelSize(of: image)
        let x = min(Int(pixel.width * fx), Int(pixel.width) - 1)
        let y = min(Int(pixel.height * fy), Int(pixel.height) - 1)
        guard let color = TestImageFactory.pixelColor(of: image, x: x, y: y) else { return -1 }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return (r + g + b) / 3
    }

    /// blackAndWhite で暗い下部の紙も白・文字バーも黒になることを検証する。
    /// - 入力: なし
    /// - 出力: なし
    /// - 処理: 陰影付き合成画像へ blackAndWhite を適用し、上部・下部の
    ///   紙サンプル ≥0.9、バーサンプル ≤0.1 を検査する。
    ///   旧実装（一律閾値 0.5）では下部紙が黒化し失敗する回帰テスト
    func testBlackAndWhiteLiftsShadedPaper() throws {
        let result = try processor.apply(.blackAndWhite, to: makeShadedPaper())
        // 上部: 紙は白、バーは黒
        XCTAssertGreaterThanOrEqual(brightness(of: result, fx: 0.5, fy: 0.05), 0.9, "top paper")
        XCTAssertLessThanOrEqual(brightness(of: result, fx: 0.5, fy: 0.068), 0.1, "top bar")
        // 下部: 陰のある紙も白、バーは黒（ここが旧実装で失敗する）
        XCTAssertGreaterThanOrEqual(brightness(of: result, fx: 0.5, fy: 0.875), 0.9, "bottom paper")
        XCTAssertLessThanOrEqual(brightness(of: result, fx: 0.5, fy: 0.93), 0.1, "bottom bar")
    }

    func testBlackAndWhiteKeepsFinePrintOnShadowedSmallPage() throws {
        let width = 180, height = 240
        let size = CGSize(width: CGFloat(width), height: CGFloat(height))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            for y in 0..<height {
                let value = 0.18 + 0.08 * CGFloat(y) / CGFloat(height - 1)
                UIColor(white: value, alpha: 1).setFill()
                context.fill(CGRect(x: 0, y: CGFloat(y), width: CGFloat(width), height: 1))
            }
            UIColor(white: 0.05, alpha: 1).setFill()
            context.fill(CGRect(x: 22, y: 120, width: 90, height: 1))
            ("FINE" as NSString).draw(at: CGPoint(x: 22, y: 100), withAttributes: [
                .font: UIFont.systemFont(ofSize: 8),
                .foregroundColor: UIColor(white: 0.05, alpha: 1)
            ])
            UIColor(white: 32.0 / 255.0, alpha: 1).setFill()
            context.fill(CGRect(x: 145, y: 190, width: 24, height: 24))
        }
        var modelLoadCount = 0
        let enhancer = DocResEnhancer(modelLoader: {
            modelLoadCount += 1
            throw DocResModelLoadingError.restartRequired
        })
        let result = try DocumentImageProcessor(enhancer: enhancer).apply(.blackAndWhite, to: image)

        XCTAssertEqual(modelLoadCount, 0)
        XCTAssertGreaterThan(brightness(of: result, fx: 10.0 / CGFloat(width), fy: 20.0 / CGFloat(height)), 0.75,
                             "shadowed paper was not lifted")
        XCTAssertLessThan(brightness(of: result, fx: 60.0 / CGFloat(width), fy: 120.0 / CGFloat(height)), 0.1,
                          "synthetic hairline was lost")
        XCTAssertLessThan(brightness(of: result, fx: 157.0 / CGFloat(width), fy: 202.0 / CGFloat(height)), 0.1,
                          "dark fill was lifted")

        let sourcePixels = try PageBitmap(XCTUnwrap(image.cgImage)).data
        let resultPixels = try PageBitmap(XCTUnwrap(result.cgImage)).data
        var glyphPixelCount = 0
        for y in 0..<height where !(117..<124).contains(y) {
            for x in 18..<70 {
                let offset = (y * width + x) * 4
                let sourceLuma = (Int(sourcePixels[offset]) + Int(sourcePixels[offset + 1]) +
                                  Int(sourcePixels[offset + 2])) / 3
                if sourceLuma < 24 {
                    glyphPixelCount += 1
                    let resultLuma = (Int(resultPixels[offset]) + Int(resultPixels[offset + 1]) +
                                      Int(resultPixels[offset + 2])) / 3
                    XCTAssertLessThan(resultLuma, 26, "glyph pixel at (\(x), \(y)) was lost")
                }
            }
        }
        XCTAssertGreaterThan(glyphPixelCount, 5, "synthetic text mask was empty")
    }

    /// enhanced で暗い下部の紙が明るく持ち上がることを検証する。
    /// - 入力: なし
    /// - 出力: なし
    /// - 処理: 下部紙 ≥0.85、バー ≤0.3 を検査する
    func testEnhancedLiftsShadedPaper() throws {
        let result = try processor.apply(.enhanced, to: makeShadedPaper())
        XCTAssertGreaterThanOrEqual(brightness(of: result, fx: 0.5, fy: 0.875), 0.85, "bottom paper")
        XCTAssertLessThanOrEqual(brightness(of: result, fx: 0.5, fy: 0.93), 0.3, "bottom bar")
    }

    func testEnhancedPreservesWarmCastRatiosAndColoredMarks() throws {
        let size = CGSize(width: 240, height: 160)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let paper = UIColor(red: 0.88, green: 0.77, blue: 0.65, alpha: 1)
        let yellow = UIColor(red: 0.96, green: 0.84, blue: 0.12, alpha: 1)
        let pink = UIColor(red: 0.91, green: 0.58, blue: 0.70, alpha: 1)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            paper.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            yellow.setFill()
            context.fill(CGRect(x: 20, y: 40, width: 80, height: 80))
            pink.setFill()
            context.fill(CGRect(x: 140, y: 40, width: 80, height: 80))
        }
        let result = try DocumentImageProcessor(enhancer: DocResEnhancer(model: nil)).apply(.enhanced, to: image)
        func components(_ image: UIImage, x: Int, y: Int) throws -> (CGFloat, CGFloat, CGFloat) {
            let color = try XCTUnwrap(TestImageFactory.pixelColor(of: image, x: x, y: y))
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.getRed(&r, green: &g, blue: &b, alpha: &a)
            return (r, g, b)
        }
        let sourcePaper = try components(image, x: 10, y: 20)
        let outputPaper = try components(result, x: 10, y: 20)
        XCTAssertEqual((outputPaper.1 - outputPaper.2) / ((outputPaper.0 + outputPaper.1 + outputPaper.2) / 3),
                       (sourcePaper.1 - sourcePaper.2) / ((sourcePaper.0 + sourcePaper.1 + sourcePaper.2) / 3),
                       accuracy: 0.04)
        let outputYellow = try components(result, x: 60, y: 80)
        let outputPink = try components(result, x: 180, y: 80)
        XCTAssertGreaterThan(abs(outputYellow.0 - outputYellow.2), 0.3)
        XCTAssertGreaterThan(abs(outputPink.0 - outputPink.1), 0.15)
        let yellowGreenBlueContrast = outputYellow.1 / outputYellow.2 - outputPaper.1 / outputPaper.2
        let pinkRedGreenContrast = outputPink.0 / outputPink.1 - outputPaper.0 / outputPaper.1
        XCTAssertGreaterThan(yellowGreenBlueContrast, 2.0)
        XCTAssertGreaterThan(pinkRedGreenContrast, 0.2)
    }

    func testEnhancedKeepsDarkBlueDistinctFromBlack() throws {
        let size = CGSize(width: 128, height: 80)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let darkBlue = UIColor(red: 0.015, green: 0.035, blue: 0.14, alpha: 1)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            darkBlue.setFill()
            context.fill(CGRect(x: 64, y: 0, width: 64, height: size.height))
        }
        let enhanced = try DocumentImageProcessor(enhancer: DocResEnhancer(model: nil))
            .apply(.enhanced, to: image)
        let black = colorComponents(try XCTUnwrap(TestImageFactory.pixelColor(of: enhanced, x: 32, y: 40)))
        let blue = colorComponents(try XCTUnwrap(TestImageFactory.pixelColor(of: enhanced, x: 96, y: 40)))

        XCTAssertLessThan(black.red + black.green + black.blue, 0.02)
        XCTAssertGreaterThan(blue.blue, blue.red + 0.02)
        XCTAssertGreaterThan(blue.red + blue.green + blue.blue,
                             black.red + black.green + black.blue + 0.03)
    }

    func testBlackAndWhitePreservesYellowContrastAcrossGrayAndLightBlueBackgrounds() throws {
        let size = CGSize(width: 450, height: 150)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let backgrounds: [UIColor] = [.init(white: 0.26, alpha: 1), .init(white: 0.30, alpha: 1),
                                      .init(white: 0.36, alpha: 1), .init(white: 0.42, alpha: 1),
                                      .init(red: 0.35, green: 0.62, blue: 0.95, alpha: 1)]
        let backgroundLabels = ["gray 0.26", "gray 0.30", "gray 0.36", "gray 0.42", "light blue"]
        let yellow = UIColor(red: 0.98, green: 0.82, blue: 0.05, alpha: 1)
        let yellowSource = colorComponents(yellow)
        let yellowSourceLuma = 0.299 * Double(yellowSource.red)
            + 0.587 * Double(yellowSource.green) + 0.114 * Double(yellowSource.blue)
        let font = UIFont.systemFont(ofSize: 24)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            for (index, background) in backgrounds.enumerated() {
                background.setFill()
                context.fill(CGRect(x: CGFloat(index * 90), y: 0, width: 90, height: 150))
                ("Y" as NSString).draw(at: CGPoint(x: CGFloat(index * 90 + 28), y: 55),
                    withAttributes: [.font: font, .foregroundColor: yellow])
            }
        }
        let mask = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for index in backgrounds.indices {
                ("Y" as NSString).draw(at: CGPoint(x: CGFloat(index * 90 + 28), y: 55),
                    withAttributes: [.font: font, .foregroundColor: UIColor.white])
            }
        }
        let result = try processor.apply(.blackAndWhite, to: image)
        let pixels = try PageBitmap(XCTUnwrap(result.cgImage))
        let maskPixels = try PageBitmap(XCTUnwrap(mask.cgImage))
        for index in backgrounds.indices {
            var glyph = [Double](), backdrop = [Double]()
            for y in 50..<105 {
                for x in (index * 90 + 12)..<(index * 90 + 78) {
                    if maskPixels.luminance(atX: Double(x), y: Double(y)) > 220 {
                        glyph.append(pixels.luminance(atX: Double(x), y: Double(y)))
                    }
                }
            }
            for y in 115..<140 {
                for x in (index * 90 + 12)..<(index * 90 + 78) {
                    backdrop.append(pixels.luminance(atX: Double(x), y: Double(y)))
                }
            }
            let backgroundRGB = colorComponents(backgrounds[index])
            let backgroundSourceLuma = 0.299 * Double(backgroundRGB.red)
                + 0.587 * Double(backgroundRGB.green) + 0.114 * Double(backgroundRGB.blue)
            let inputDetails = String(format: "background=%@ RGB=(%.3f,%.3f,%.3f) sourceLuma=%.3f yellowRGB=(%.3f,%.3f,%.3f) yellowLuma=%.3f glyphPixels=%d",
                backgroundLabels[index], Double(backgroundRGB.red), Double(backgroundRGB.green),
                Double(backgroundRGB.blue), backgroundSourceLuma, Double(yellowSource.red),
                Double(yellowSource.green), Double(yellowSource.blue), yellowSourceLuma, glyph.count)
            XCTAssertGreaterThan(glyph.count, 5, inputDetails)
            guard glyph.count > 5, !backdrop.isEmpty else { continue }
            let glyphMean = glyph.reduce(0, +) / Double(glyph.count)
            let backdropMean = backdrop.reduce(0, +) / Double(backdrop.count)
            let difference = glyphMean - backdropMean
            let details = String(format: "background=%@ RGB=(%.3f,%.3f,%.3f) sourceLuma=%.3f yellowRGB=(%.3f,%.3f,%.3f) yellowLuma=%.3f glyphPixels=%d outputGlyphMean=%.1f outputBackdropMean=%.1f difference=%.1f",
                backgroundLabels[index], Double(backgroundRGB.red), Double(backgroundRGB.green),
                Double(backgroundRGB.blue), backgroundSourceLuma, Double(yellowSource.red),
                Double(yellowSource.green), Double(yellowSource.blue), yellowSourceLuma, glyph.count,
                glyphMean, backdropMean, difference)
            XCTAssertGreaterThan(abs(difference), 20, "bright ink lost contrast: \(details)")
        }
    }

    func testBlackAndWhiteKeepsNearEqualLumaColoredInkDark() throws {
        let size = CGSize(width: 180, height: 120)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let ink = UIColor(red: 0.10, green: 0.29, blue: 0.95, alpha: 1)
        let font = UIFont.systemFont(ofSize: 28)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(white: 0.30, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            ("Y" as NSString).draw(at: CGPoint(x: 70, y: 35),
                                   withAttributes: [.font: font, .foregroundColor: ink])
        }
        let mask = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            ("Y" as NSString).draw(at: CGPoint(x: 70, y: 35),
                withAttributes: [.font: font, .foregroundColor: UIColor.white])
        }
        let result = try processor.apply(.blackAndWhite, to: image)
        let pixels = try PageBitmap(XCTUnwrap(result.cgImage))
        let maskPixels = try PageBitmap(XCTUnwrap(mask.cgImage))
        var glyph = [Double](), backdrop = [Double]()
        for y in 32..<82 {
            for x in 60..<120 where maskPixels.luminance(atX: Double(x), y: Double(y)) > 220 {
                glyph.append(pixels.luminance(atX: Double(x), y: Double(y)))
            }
        }
        for y in 92..<112 {
            for x in 40..<140 {
                backdrop.append(pixels.luminance(atX: Double(x), y: Double(y)))
            }
        }

        let background = colorComponents(UIColor(white: 0.30, alpha: 1))
        let inkSource = colorComponents(ink)
        let backgroundLuma = 0.299 * Double(background.red) + 0.587 * Double(background.green)
            + 0.114 * Double(background.blue)
        let inkLuma = 0.299 * Double(inkSource.red) + 0.587 * Double(inkSource.green)
            + 0.114 * Double(inkSource.blue)
        let inputDetails = String(format: "background=gray 0.30 RGB=(%.3f,%.3f,%.3f) sourceLuma=%.3f inkRGB=(%.3f,%.3f,%.3f) inkLuma=%.3f glyphPixels=%d",
            Double(background.red), Double(background.green), Double(background.blue), backgroundLuma,
            Double(inkSource.red), Double(inkSource.green), Double(inkSource.blue), inkLuma,
            glyph.count)
        XCTAssertGreaterThan(glyph.count, 5, inputDetails)
        guard glyph.count > 5, !backdrop.isEmpty else { return }
        let glyphMean = glyph.reduce(0, +) / Double(glyph.count)
        let backdropMean = backdrop.reduce(0, +) / Double(backdrop.count)
        let separation = backdropMean - glyphMean
        let details = String(format: "background=gray 0.30 RGB=(%.3f,%.3f,%.3f) sourceLuma=%.3f inkRGB=(%.3f,%.3f,%.3f) inkLuma=%.3f glyphPixels=%d outputGlyphMean=%.1f outputBackdropMean=%.1f separation=%.1f",
            Double(background.red), Double(background.green), Double(background.blue), backgroundLuma,
            Double(inkSource.red), Double(inkSource.green), Double(inkSource.blue), inkLuma,
            glyph.count, glyphMean, backdropMean, separation)
        XCTAssertGreaterThan(separation, 20, "near-equal-luma colored ink should retain its dark separation: \(details)")
    }

    /// grayscale で R==G==B を保ち暗い下部の紙が明るくなることを検証する。
    /// - 入力: なし
    /// - 出力: なし
    /// - 処理: 下部紙の R,G,B が ±2/255 で一致し明度 ≥0.85 を検査する
    func testGrayscaleNeutralAndLiftsShadedPaper() throws {
        let result = try processor.apply(.grayscale, to: makeShadedPaper())
        let pixel = TestImageFactory.pixelSize(of: result)
        let color = try XCTUnwrap(TestImageFactory.pixelColor(
            of: result, x: Int(pixel.width / 2), y: Int(pixel.height * 0.875)))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertEqual(r, g, accuracy: 2.0 / 255)
        XCTAssertEqual(g, b, accuracy: 2.0 / 255)
        XCTAssertGreaterThanOrEqual((r + g + b) / 3, 0.85, "bottom paper")
    }

    /// 全フィルタでピクセルサイズが保持されることを検証する。
    /// - 入力: なし
    /// - 出力: なし
    /// - 処理: 各フィルタ適用後のピクセルサイズを入力と比較する
    func testFiltersPreservePixelSize() throws {
        let image = TestImageFactory.solid(.orange, size: CGSize(width: 200, height: 100))
        for filter in PageFilter.allCases {
            let result = try processor.apply(filter, to: image)
            XCTAssertEqual(TestImageFactory.pixelSize(of: result),
                           CGSize(width: 200, height: 100),
                           "filter \(filter.rawValue) changed pixel size")
        }
    }

    /// 1 回転で縦横が入れ替わることを検証する。
    /// - 入力: なし
    /// - 出力: なし
    /// - 処理: 200x100 を 1 回転して 100x200 になることを検査する
    func testRotateOneTurnSwapsDimensions() throws {
        let image = TestImageFactory.solid(.blue, size: CGSize(width: 200, height: 100))
        let result = try processor.rotate(image, quarterTurns: 1)
        XCTAssertEqual(TestImageFactory.pixelSize(of: result), CGSize(width: 100, height: 200))
    }

    /// 4 回転と 0 回転でサイズが変わらないことを検証する。
    /// - 入力: なし
    /// - 出力: なし
    /// - 処理: quarterTurns 4 と 0 で 200x100 のままであることを検査する
    func testRotateFourAndZeroKeepSize() throws {
        let image = TestImageFactory.solid(.blue, size: CGSize(width: 200, height: 100))
        XCTAssertEqual(TestImageFactory.pixelSize(of: try processor.rotate(image, quarterTurns: 4)),
                       CGSize(width: 200, height: 100))
        XCTAssertEqual(TestImageFactory.pixelSize(of: try processor.rotate(image, quarterTurns: 0)),
                       CGSize(width: 200, height: 100))
    }

    /// 長辺が上限を超える横長画像が上限まで縮小されることを検証する。
    /// - 入力: なし
    /// - 出力: なし
    /// - 処理: 4000x3000 を downscaled(3000) して 3000x2250 になることを検査する
    func testDownscaledShrinksLargeLandscapeImage() throws {
        let image = TestImageFactory.solid(.blue, size: CGSize(width: 4000, height: 3000))
        let result = try processor.downscaled(image)
        XCTAssertEqual(TestImageFactory.pixelSize(of: result), CGSize(width: 3000, height: 2250))
    }

    /// 長辺が上限以内の画像はピクセルサイズが変わらないことを検証する。
    /// - 入力: なし
    /// - 出力: なし
    /// - 処理: 1000x800 を downscaled(3000) して 1000x800 のままであることを検査する
    func testDownscaledKeepsSmallImage() throws {
        let image = TestImageFactory.solid(.blue, size: CGSize(width: 1000, height: 800))
        let result = try processor.downscaled(image)
        XCTAssertEqual(TestImageFactory.pixelSize(of: result), CGSize(width: 1000, height: 800))
    }

    /// 縦長画像も長辺基準で縮小されることを検証する。
    /// - 入力: なし
    /// - 出力: なし
    /// - 処理: 3000x4000 を downscaled(3000) して 2250x3000 になることを検査する
    func testDownscaledShrinksLargePortraitImage() throws {
        let image = TestImageFactory.solid(.blue, size: CGSize(width: 3000, height: 4000))
        let result = try processor.downscaled(image)
        XCTAssertEqual(TestImageFactory.pixelSize(of: result), CGSize(width: 2250, height: 3000))
    }

    /// -1 回転と 3 回転が同じサイズになることを検証する。
    /// - 入力: なし
    /// - 出力: なし
    /// - 処理: quarterTurns -1 と 3 のピクセルサイズを比較する
    func testRotateMinusOneEqualsRotateThree() throws {
        let image = TestImageFactory.solid(.blue, size: CGSize(width: 200, height: 100))
        let minusOne = try processor.rotate(image, quarterTurns: -1)
        let three = try processor.rotate(image, quarterTurns: 3)
        XCTAssertEqual(TestImageFactory.pixelSize(of: minusOne),
                       TestImageFactory.pixelSize(of: three))
    }

    private func shadingCorrected(_ image: UIImage) throws -> UIImage {
        let source = try XCTUnwrap(image.cgImage)
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let ciImage = CIImage(cgImage: source, options: [.colorSpace: sRGB])
        let corrected = try ShadingCorrector.flattened(ciImage)
        return UIImage(cgImage: try XCTUnwrap(
            ImageRendering.context.createCGImage(corrected, from: corrected.extent,
                                                 format: .RGBA8, colorSpace: sRGB)
        ))
    }

    private func colorComponents(_ color: UIColor) -> (red: CGFloat, green: CGFloat, blue: CGFloat) {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return (red, green, blue)
    }

    private func blackAndWhiteStageMeans(
        for image: UIImage,
        labelX: Range<Int>,
        labelY: Range<Int>,
        paperX: Range<Int>,
        paperY: Range<Int>
    ) throws -> [(name: String, label: Double, paper: Double)] {
        try blackAndWhiteStages(for: image).map { stage in
            (
                name: stage.name,
                label: try meanLuminance(stage.image, x: labelX, y: labelY),
                paper: try meanLuminance(stage.image, x: paperX, y: paperY)
            )
        }
    }

    private func blackAndWhiteStages(for image: UIImage, includeStrokeRecovery: Bool = true)
        throws -> [(name: String, image: CIImage)] {
        let source = CIImage(cgImage: try XCTUnwrap(image.cgImage))
        let flat = try ShadingCorrector.flattened(source)
        let gray = try ShadingCorrector.grayscale(flat)
        let extent = source.extent
        let radius = 0.008 * max(extent.width, extent.height)
        guard let local = CIFilter(name: "CIGaussianBlur", parameters: [
            kCIInputImageKey: gray.clampedToExtent(),
            kCIInputRadiusKey: radius
        ])?.outputImage else {
            throw ImageProcessingError.filterFailed("CIGaussianBlur")
        }
        guard let ratio = CIFilter(name: "CIDivideBlendMode", parameters: [
            kCIInputImageKey: local.cropped(to: extent),
            kCIInputBackgroundImageKey: gray
        ])?.outputImage else {
            throw ImageProcessingError.filterFailed("CIDivideBlendMode")
        }
        let adaptive = try ShadingCorrector.ramp(ratio.cropped(to: extent), lo: 0.72, hi: 0.97)
        let global = try ShadingCorrector.ramp(gray, lo: 0.20, hi: 0.45)
        guard let colorLocal = CIFilter(name: "CIGaussianBlur", parameters: [
            kCIInputImageKey: flat.clampedToExtent(),
            kCIInputRadiusKey: radius
        ])?.outputImage else {
            throw ImageProcessingError.filterFailed("CIGaussianBlur")
        }
        let chroma = try ShadingCorrector.chromaticDifference(flat, from: colorLocal.cropped(to: extent))
        let chromaticRamp = try ShadingCorrector.ramp(chroma, lo: 0.018, hi: 0.07)
        guard let chromatic = CIFilter(name: "CIColorMatrix", parameters: [
            kCIInputImageKey: chromaticRamp,
            "inputRVector": CIVector(x: -0.75, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: -0.75, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: -0.75, w: 0),
            "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: 0)
        ])?.outputImage else {
            throw ImageProcessingError.filterFailed("CIColorMatrix")
        }
        guard let combined = CIFilter(name: "CIMinimumCompositing", parameters: [
            kCIInputImageKey: adaptive,
            kCIInputBackgroundImageKey: global
        ])?.outputImage else {
            throw ImageProcessingError.filterFailed("CIMinimumCompositing")
        }
        guard let colorCombined = CIFilter(name: "CIMinimumCompositing", parameters: [
            kCIInputImageKey: combined.cropped(to: extent),
            kCIInputBackgroundImageKey: chromatic
        ])?.outputImage else {
            throw ImageProcessingError.filterFailed("CIMinimumCompositing")
        }
        let control = try ShadingCorrector.preserveBrightChromaticContrast(
            colorCombined.cropped(to: extent), source: gray, local: local.cropped(to: extent),
            chromatic: chromaticRamp
        )
        let final = includeStrokeRecovery ? try ShadingCorrector.preserveDarkStrokesOnBrightPaper(
            control, source: source, radius: radius
        ) : control
        return [
            ("source", source), ("flat", flat), ("gray", gray),
            ("local", local.cropped(to: extent)), ("ratio", ratio.cropped(to: extent)),
            ("adaptive", adaptive), ("global", global), ("chroma", chroma),
            ("chroma-ramp", chromaticRamp), ("chromatic-mask", chromatic),
            ("combined", combined.cropped(to: extent)),
            ("color-combined", colorCombined.cropped(to: extent)),
            ("control", control), ("final", final)
        ]
    }

    private func meanLuminance(_ image: CIImage, x: Range<Int>, y: Range<Int>) throws -> Double {
        let extent = image.extent
        guard let rendered = ImageRendering.context.createCGImage(image.cropped(to: extent), from: extent) else {
            throw ImageProcessingError.renderFailed
        }
        let pixels = try PageBitmap(rendered)
        let values = y.flatMap { row in x.map { pixels.luminance(atX: Double($0), y: Double(row)) } }
        return values.reduce(0, +) / Double(values.count)
    }
}
