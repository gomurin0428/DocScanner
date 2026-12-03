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
}
