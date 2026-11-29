import CoreImage

/// 書類画像の照明ムラ（陰影）を除去して平坦化するユーティリティ。
/// 背景（紙の明るさ）を推定し、上限付きの共通 RGB ゲインで平坦化する。
enum ShadingCorrector {
    private static let luminanceLevelKernel = CIColorKernel(source: """
    kernel vec4 luminanceLevel(__sample source, __sample target) {
        float sourceLuma = dot(source.rgb, vec3(0.2126, 0.7152, 0.0722));
        float targetLuma = dot(target.rgb, vec3(0.2126, 0.7152, 0.0722));
        float gain = targetLuma / max(sourceLuma, 0.00001);
        vec3 color = source.rgb * gain;
        float maximum = max(source.r, max(source.g, source.b));
        float correctedMaximum = maximum * gain;
        float scale = 1.0;
        if (gain > 1.0 && correctedMaximum > 0.9) {
            float gainIncrease = maximum * (gain - 1.0);
            float beforeKnee = min(gainIncrease, max(0.0, 0.9 - maximum));
            float aboveKnee = max(0.0, gainIncrease - beforeKnee);
            float headroom = max(0.0, 1.0 - maximum - beforeKnee);
            float mappedMaximum = maximum + beforeKnee
                + headroom * (1.0 - exp(-aboveKnee / max(headroom, 0.00001)));
            scale = mappedMaximum / correctedMaximum;
        }
        return vec4(color * scale, source.a);
    }
    """)

    private static let brightContrastKernel = CIColorKernel(source: """
    kernel vec4 preserveBrightChromatic(__sample processedColor, __sample inputColor,
                                        __sample backgroundColor, __sample chromaSignal) {
        float sourceLuma = dot(inputColor.rgb, vec3(0.299, 0.587, 0.114));
        float localLuma = dot(backgroundColor.rgb, vec3(0.299, 0.587, 0.114));
        float localOutput = clamp((localLuma - 0.20) / 0.25, 0.0, 1.0);
        float brightContrast = max(0.0, sourceLuma - localLuma) / 0.25 * chromaSignal.r;
        float minimumOutput = clamp(localOutput + brightContrast, 0.0, 1.0);
        float value = processedColor.r;
        float currentSeparation = abs(processedColor.r - localOutput);
        float candidateOutput = max(processedColor.r, minimumOutput);
        float candidateSeparation = abs(candidateOutput - localOutput);
        float requiredSeparation = 0.25 * chromaSignal.r;
        if (localOutput < 0.5 && sourceLuma > localLuma && chromaSignal.r > 0.0
            && candidateSeparation > currentSeparation
            && candidateSeparation >= requiredSeparation) {
            value = candidateOutput;
        }
        return vec4(value, value, value, 1.0);
    }
    """)

    private static let existingInkLevel: CGFloat = 0.55

    private static let faintStrokeKernel = CIKernel(source: """
    float lumaAt(sampler image, vec2 point) {
        return sample(image, samplerTransform(image, point)).r;
    }

    bool hasShoulders(sampler source, vec2 point, vec2 offset, float center) {
        float a = lumaAt(source, point + offset) - center;
        float b = lumaAt(source, point - offset) - center;
        return min(a, b) >= 0.012 && max(a, b) >= 0.018;
    }

    bool isStrokeAxis(sampler source, vec2 point, vec2 axis, float center, float probe) {
        if (!(hasShoulders(source, point, axis, center) || hasShoulders(source, point, probe * axis, center))) {
            return false;
        }
        vec2 tangent = vec2(-axis.y, axis.x);
        return min(lumaAt(source, point + tangent), lumaAt(source, point - tangent)) <= center + 0.024;
    }

    bool descendsToInk(sampler source, sampler control, vec2 point,
                       float center, float reach, float inkLevel) {
        vec2 h = vec2(1.0, 0.0);
        vec2 v = vec2(0.0, 1.0);
        vec2 gradient = vec2(lumaAt(source, point + h) - lumaAt(source, point - h),
                             lumaAt(source, point + v) - lumaAt(source, point - v));
        float magnitude = length(gradient);
        if (magnitude <= 0.014) {
            return false;
        }
        vec2 downhill = -gradient / magnitude;
        float previous = center;
        for (int tap = 1; tap <= 9; tap++) {
            float i = float(tap);
            float distance = i <= 4.0 ? i : 4.0 + (reach - 4.0) * (i - 4.0) / 5.0;
            vec2 next = point + distance * downhill;
            float current = lumaAt(source, next);
            if (current > min(center, previous) + 0.004) {
                return false;
            }
            if (lumaAt(control, next) <= inkLevel) {
                return true;
            }
            previous = current;
        }
        return false;
    }

    bool hasSharpeningRing(sampler source, sampler control, vec2 point, vec2 inward,
                           float center, float probe, float reach, float inkLevel) {
        float crest = center;
        float offset = 0.0;
        for (int tap = 1; tap <= 6; tap++) {
            float distance = float(tap);
            float luma = lumaAt(source, point + distance * inward);
            if (luma > crest) {
                crest = luma;
                offset = distance;
            }
        }
        if (crest < center + 0.026) {
            return false;
        }
        float paper = max(lumaAt(source, point - (probe + 2.0) * inward),
                          lumaAt(source, point - (probe + 4.0) * inward));
        paper = max(paper, lumaAt(source, point - (probe + 6.0) * inward));
        if (crest < paper + 0.018 || paper < center + 0.012) {
            return false;
        }
        vec2 peak = point + offset * inward;
        vec2 tangent = 1.25 * vec2(-inward.y, inward.x);
        bool crestLeft = lumaAt(source, peak + tangent) >= paper + 0.012;
        bool crestRight = lumaAt(source, peak - tangent) >= paper + 0.012;
        if (!crestLeft && !crestRight) {
            return false;
        }
        for (int tap = 1; tap <= 12; tap++) {
            float distance = offset + (reach - offset) * float(tap) / 12.0;
            vec2 ink = point + distance * inward;
            if (lumaAt(control, ink) <= inkLevel &&
                ((crestLeft && lumaAt(control, ink + tangent) <= inkLevel) ||
                 (crestRight && lumaAt(control, ink - tangent) <= inkLevel))) {
                return true;
            }
        }
        return false;
    }

    kernel vec4 recoverFaintStroke(sampler control, sampler source, sampler candidate, sampler nearbyControl,
                                  float inkLevel, float probe, float reach) {
        vec2 point = destCoord();
        vec4 original = sample(control, samplerTransform(control, point));
        if (lumaAt(nearbyControl, point) <= inkLevel) {
            return original;
        }
        vec4 evidence = sample(candidate, samplerTransform(candidate, point));
        if (evidence.a == 0.0 || evidence.r >= original.r) {
            return original;
        }
        float center = lumaAt(source, point);
        float axialProbe = probe >= 3.5 ? 4.0 : 3.0;
        float diagonalProbe = 0.70710678 * probe + 0.5 >= 3.0 ? 3.0 : 2.0;
        bool ridge = isStrokeAxis(source, point, vec2(1.0, 0.0), center, axialProbe) ||
                     isStrokeAxis(source, point, vec2(0.0, 1.0), center, axialProbe) ||
                     isStrokeAxis(source, point, vec2(1.0, 1.0), center, diagonalProbe) ||
                     isStrokeAxis(source, point, vec2(1.0, -1.0), center, diagonalProbe);
        if (!ridge || descendsToInk(source, control, point, center, reach, inkLevel)) {
            return original;
        }
        for (int index = 0; index < 8; index++) {
            float angle = float(index) * 0.78539816;
            vec2 inward = vec2(cos(angle), sin(angle));
            if (hasSharpeningRing(source, control, point, inward, center, probe, reach, inkLevel)) {
                return original;
            }
        }
        return vec4(evidence.r, evidence.r, evidence.r, original.a);
    }
    """)

    private static let faintStrokePaperKernel = CIKernel(source: """
    float paperLuma(sampler image, vec2 point) {
        return sample(image, samplerTransform(image, point)).r;
    }

    float paperMedian(float p0, float p1, float p2, float p3,
                      float p4, float p5, float p6, float p7) {
        float a = p0;
        float b = p1;
        float c = p2;
        float d = p3;
        float e = p4;
        float f = p5;
        float g = p6;
        float h = p7;
        float t = min(a, b); b = max(a, b); a = t;
        t = min(c, d); d = max(c, d); c = t;
        t = min(e, f); f = max(e, f); e = t;
        t = min(g, h); h = max(g, h); g = t;
        t = min(a, c); c = max(a, c); a = t;
        t = min(b, d); d = max(b, d); b = t;
        t = min(e, g); g = max(e, g); e = t;
        t = min(f, h); h = max(f, h); f = t;
        t = min(b, c); c = max(b, c); b = t;
        t = min(f, g); g = max(f, g); f = t;
        t = min(a, e); e = max(a, e); a = t;
        t = min(d, h); h = max(d, h); d = t;
        t = min(b, f); f = max(b, f); b = t;
        t = min(c, g); g = max(c, g); c = t;
        t = min(b, e); e = max(b, e); b = t;
        t = min(d, g); g = max(d, g); d = t;
        t = min(c, e); e = max(c, e); c = t;
        t = min(d, f); f = max(d, f); d = t;
        t = min(d, e); e = max(d, e); d = t;
        if (e > 1.0) { return -1.0; }
        if (f > 1.0) { return c; }
        if (g > 1.0) { return 0.5 * (c + d); }
        if (h > 1.0) { return d; }
        return 0.5 * (d + e);
    }

    float paperTap(sampler source, sampler control, vec2 point, float inkLevel) {
        if (paperLuma(control, point) <= inkLevel) { return 2.0; }
        return clamp(paperLuma(source, point), 0.0, 1.0);
    }

    float paperDeviation(float value, float median) {
        if (value > 1.0) { return 2.0; }
        return abs(value - median);
    }

    kernel vec4 faintStrokePaper(sampler source, sampler control, float inkLevel) {
        vec2 point = destCoord();
        float center = paperLuma(source, point);
        float minimumDepth = 0.055;
        if (center > 1.0 - minimumDepth) {
            return vec4(0.0);
        }
        float a = paperTap(source, control, point + vec2(7.0, 3.0), inkLevel);
        float b = paperTap(source, control, point - vec2(7.0, 3.0), inkLevel);
        float c = paperTap(source, control, point + vec2(7.0, -3.0), inkLevel);
        float d = paperTap(source, control, point - vec2(7.0, -3.0), inkLevel);
        float e = paperTap(source, control, point + vec2(3.0, 7.0), inkLevel);
        float f = paperTap(source, control, point - vec2(3.0, 7.0), inkLevel);
        float g = paperTap(source, control, point + vec2(3.0, -7.0), inkLevel);
        float h = paperTap(source, control, point - vec2(3.0, -7.0), inkLevel);
        float median = paperMedian(a, b, c, d, e, f, g, h);
        float depth = median - center;
        if (depth < minimumDepth) {
            return vec4(0.0);
        }
        float mad = paperMedian(paperDeviation(a, median), paperDeviation(b, median),
                                paperDeviation(c, median), paperDeviation(d, median),
                                paperDeviation(e, median), paperDeviation(f, median),
                                paperDeviation(g, median), paperDeviation(h, median));
        if (depth < 3.0 * mad) {
            return vec4(0.0);
        }
        float brightPaper = smoothstep(0.72, 0.87, median);
        float stroke = smoothstep(0.035, 0.13, depth);
        float value = 1.0 - 0.85 * brightPaper * stroke;
        return vec4(value, value, value, 1.0);
    }
    """)

    private static let chromaticDifferenceKernel = CIColorKernel(source: """
    kernel vec4 chromaticDifference(__sample source, __sample background) {
        vec3 delta = source.rgb - background.rgb;
        float lumaDelta = dot(delta, vec3(0.299, 0.587, 0.114));
        float chromaticDifference = max(abs(delta.r - delta.g),
                                        max(abs(delta.g - delta.b), abs(delta.b - delta.r)));
        float brightTransition = clamp((lumaDelta - 0.02) / 0.08, 0.0, 1.0);
        float sourceMaximum = max(source.r, max(source.g, source.b));
        float sourceMinimum = min(source.r, min(source.g, source.b));
        float sourceSaturation = (sourceMaximum - sourceMinimum) / max(sourceMaximum, 0.0001);
        float neutralTransition = clamp((sourceSaturation - 0.08) / 0.32, 0.0, 1.0);
        float neutralInk = 1.0 - neutralTransition * neutralTransition * (3.0 - 2.0 * neutralTransition);
        float darkInk = 1.0 - brightTransition * neutralInk;
        float difference = chromaticDifference * darkInk;
        return vec4(difference, difference, difference, 1.0);
    }
    """)

    private static let correctionKernel = CIColorKernel(source: """
    kernel vec4 shadingCorrection(__sample source, __sample illumination) {
        float alpha = source.a;
        vec3 color = source.rgb / max(alpha, 0.00001);
        float light = dot(illumination.rgb, vec3(0.2126, 0.7152, 0.0722));
        float sourceLight = dot(color, vec3(0.2126, 0.7152, 0.0722));
        float maximum = max(color.r, max(color.g, color.b));
        float gain = min(2.4, 1.0 / max(light, 0.01));
        float transition = clamp((sourceLight - 0.08) / 0.12, 0.0, 1.0);
        float protection = transition * transition * (3.0 - 2.0 * transition);
        gain = 1.0 + (gain - 1.0) * protection;
        float correctedMaximum = maximum * gain;
        float scale = 1.0;
        if (gain > 1.0 && correctedMaximum > 0.9) {
            float gainIncrease = maximum * (gain - 1.0);
            float beforeKnee = min(gainIncrease, max(0.0, 0.9 - maximum));
            float aboveKnee = max(0.0, gainIncrease - beforeKnee);
            float headroom = max(0.0, 1.0 - maximum - beforeKnee);
            float mappedMaximum = maximum + beforeKnee + headroom *
                (1.0 - exp(-aboveKnee / max(headroom, 0.00001)));
            scale = mappedMaximum / correctedMaximum;
        }
        return vec4(source.rgb * gain * scale, alpha);
    }
    """)

    /// 背景（紙の明るさ）を推定した画像を返す。
    /// - 入力: image … 入力 CIImage
    /// - 出力: 入力と同じ extent の背景推定画像
    /// - 処理: 長辺 512px 以下へ縮小 → CIMorphologyMaximum(radius 6) で文字を消す →
    ///   CIGaussianBlur(radius 12) でぼかす → 元サイズへ戻してクロップする
    /// - Throws: いずれかのフィルタが出力を返さない場合 ImageProcessingError.filterFailed
    static func background(of image: CIImage) throws -> CIImage {
        let extent = image.extent
        let scale = min(1, 512 / max(extent.width, extent.height))
        let transform = CGAffineTransform(scaleX: scale, y: scale)
        let small = image.clampedToExtent()
            .transformed(by: transform)
            .cropped(to: extent.applying(transform))

        guard let maxed = CIFilter(name: "CIMorphologyMaximum", parameters: [
            kCIInputImageKey: small,
            kCIInputRadiusKey: 6
        ])?.outputImage else {
            throw ImageProcessingError.filterFailed("CIMorphologyMaximum")
        }
        guard let blurred = CIFilter(name: "CIGaussianBlur", parameters: [
            kCIInputImageKey: maxed.clampedToExtent(),
            kCIInputRadiusKey: 12
        ])?.outputImage else {
            throw ImageProcessingError.filterFailed("CIGaussianBlur")
        }
        let bgSmall = blurred.cropped(to: small.extent)
        return bgSmall.clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
            .cropped(to: extent)
    }

    /// 背景の輝度から上限付きの共通 RGB ゲインを求め、照明ムラを平坦化する。
    /// - 入力: image … 入力 CIImage
    /// - 出力: 入力と同じ extent の平坦化画像
    /// - 処理: 輝度の背景マップから共通 RGB ゲインを求め、ハイライト圧縮で白飛びと色ずれを抑える
    /// - Throws: 背景推定または補正カーネルの失敗時に各エラー
    static func flattened(_ image: CIImage) throws -> CIImage {
        let illumination = try background(of: grayscale(image))
        return try applyingCorrection(to: image, using: illumination)
    }

    static func applyingCorrection(to image: CIImage, using illumination: CIImage) throws -> CIImage {
        guard let correctionKernel,
              let corrected = correctionKernel.apply(extent: image.extent,
                                                       arguments: [image, illumination]) else {
            throw ImageProcessingError.filterFailed("ShadingCorrection")
        }
        return corrected.cropped(to: image.extent)
    }

    /// グレースケール（彩度 0）に変換する。
    /// - 入力: image … 入力 CIImage
    /// - 出力: 彩度 0 の CIImage
    /// - 処理: CIColorControls を saturation 0 で適用する
    /// - Throws: フィルタ失敗時 ImageProcessingError.filterFailed
    static func grayscale(_ image: CIImage) throws -> CIImage {
        guard let output = CIFilter(name: "CIColorControls", parameters: [
            kCIInputImageKey: image,
            kCIInputSaturationKey: 0.0
        ])?.outputImage else {
            throw ImageProcessingError.filterFailed("CIColorControls")
        }
        return output
    }

    static func chromaticDifference(_ image: CIImage, from background: CIImage) throws -> CIImage {
        guard let chromaticDifferenceKernel,
              let output = chromaticDifferenceKernel.apply(extent: image.extent, arguments: [image, background]) else {
            throw ImageProcessingError.filterFailed("ChromaticDifference")
        }
        return output.cropped(to: image.extent)
    }

    /// 線形ランプ（clamp((x-lo)/(hi-lo))）を各チャンネルへ適用する。
    /// - 入力: image … 入力 CIImage、lo … 0 側の入力値、hi … 1 側の入力値
    /// - 出力: ランプ適用済みの CIImage
    /// - 処理: CIColorMatrix（スケール k=1/(hi-lo)、バイアス -lo*k）→ CIColorClamp を適用する
    /// - Throws: いずれかのフィルタが出力を返さない場合 ImageProcessingError.filterFailed
    static func ramp(_ image: CIImage, lo: Float, hi: Float) throws -> CIImage {
        let k = CGFloat(1 / (hi - lo))
        let bias = CGFloat(-lo) * k
        guard let matrix = CIFilter(name: "CIColorMatrix", parameters: [
            kCIInputImageKey: image,
            "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0),
            "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0)
        ])?.outputImage else {
            throw ImageProcessingError.filterFailed("CIColorMatrix")
        }
        guard let clamped = CIFilter(name: "CIColorClamp", parameters: [
            kCIInputImageKey: matrix
        ])?.outputImage else {
            throw ImageProcessingError.filterFailed("CIColorClamp")
        }
        return clamped
    }

    /// レベル補正（黒点・白点・ガンマ）を適用する。
    /// - 入力: image … 入力 CIImage、black … 黒点、white … 白点、gamma … ガンマ値
    /// - 出力: レベル補正済みの CIImage
    /// - 処理: ramp(black, white) → CIGammaAdjust(power gamma) を順に適用する
    /// - Throws: いずれかのフィルタが出力を返さない場合 ImageProcessingError.filterFailed
    static func levels(_ image: CIImage, black: Float, white: Float, gamma: Float) throws -> CIImage {
        let ramped = try ramp(image, lo: black, hi: white)
        guard let gammaed = CIFilter(name: "CIGammaAdjust", parameters: [
            kCIInputImageKey: ramped,
            "inputPower": gamma
        ])?.outputImage else {
            throw ImageProcessingError.filterFailed("CIGammaAdjust")
        }
        return gammaed
    }

    static func luminanceLevels(_ image: CIImage, black: Float, white: Float, gamma: Float) throws -> CIImage {
        let gray = try grayscale(image)
        let target = try levels(gray, black: black, white: white, gamma: gamma)
        guard let luminanceLevelKernel,
              let output = luminanceLevelKernel.apply(extent: image.extent, arguments: [image, target]) else {
            throw ImageProcessingError.filterFailed("LuminanceLevels")
        }
        return output.cropped(to: image.extent)
    }

    static func preserveDarkStrokesOnBrightPaper(_ output: CIImage, source: CIImage,
                                                 radius: CGFloat) throws -> CIImage {
        let gray = try grayscale(source).clampedToExtent()
        let radius = max(2, radius)
        let protection = max(2, min(5, radius * 0.25))
        let probe = max(2.5, min(4, protection * 0.8))
        let reach = max(14, protection * 4)
        let control = output.clampedToExtent()
        guard let faintStrokePaperKernel,
              let candidate = faintStrokePaperKernel.apply(extent: output.extent, roiCallback: { _, rect in
                  rect.insetBy(dx: -7, dy: -7)
              }, arguments: [gray, control, existingInkLevel]) else {
            throw ImageProcessingError.filterFailed("FaintStrokePaper")
        }
        guard let nearbyControl = CIFilter(name: "CIMorphologyMinimum", parameters: [
            kCIInputImageKey: control,
            kCIInputRadiusKey: protection
        ])?.outputImage,
        let faintStrokeKernel,
        let corrected = faintStrokeKernel.apply(extent: output.extent, roiCallback: { index, rect in
            index <= 1 ? rect.insetBy(dx: -reach - 2, dy: -reach - 2) : rect
        }, arguments: [control, gray, candidate, nearbyControl, existingInkLevel, probe, reach]) else {
            throw ImageProcessingError.filterFailed("RecoverFaintStroke")
        }
        return corrected
    }

    static func preserveBrightChromaticContrast(_ output: CIImage, source: CIImage,
                                                local: CIImage, chromatic: CIImage) throws -> CIImage {
        guard let brightContrastKernel,
              let result = brightContrastKernel.apply(extent: output.extent,
                                                       arguments: [output, source, local, chromatic]) else {
            throw ImageProcessingError.filterFailed("BrightChromaticContrast")
        }
        return result.cropped(to: output.extent)
    }
}
