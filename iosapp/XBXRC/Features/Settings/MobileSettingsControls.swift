import AudioToolbox
import Metal
import SwiftUI
import UIKit

#if !targetEnvironment(simulator)
    import MetalFX
#endif

/// 数值通过单滑动条调整，保持 44pt 触屏操作高度与等宽读数。
struct MobileIntegerSetting: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let unit: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent {
                Text("\(value) \(unit)")
                    .monospacedDigit()
            } label: {
                Text(LocalizedStringKey(title))
            }
            Slider(
                value: Binding(get: { Double(value) }, set: { value = Int($0.rounded()) }),
                in: Double(range.lowerBound)...Double(range.upperBound), step: 1
            )
            .frame(minHeight: 44)
            .accessibilityLabel(Text(LocalizedStringKey(title)))
            .accessibilityValue("\(value) \(unit)")
        }
    }
}

struct MobilePictureSettingsView: View {
    @Binding var picture: MobilePicturePreferences
    var videoContentMode: Binding<StreamingVideoContentMode>? = nil
    var onSaveDefault: (() -> Void)? = nil
    var onRestoreDefault: (() -> Void)? = nil
    var showsBack = true
    var body: some View {
        let supportsFrameInterpolation = StreamingFrameInterpolator.isSupported
        AppSettingsForm {
            Section {
                if let videoContentMode {
                    AppSettingsPicker(
                        "画面比例", selection: videoContentMode,
                        selectedTitle: videoContentMode.wrappedValue.title
                    ) {
                        ForEach(StreamingVideoContentMode.allCases, id: \.self) { mode in
                            Text(LocalizedStringKey(mode.title)).tag(mode)
                        }
                    }
                }
                AppSettingsToggle("兼容显示", isOn: $picture.compatibilityMode)
                    .appSettingsHint("使用原始画面，保留增强偏好", identifier: "picture-compatibility")
            } header: {
                Text("显示方式")
            }
            Section {
                AppSettingsToggle("超分辨率", isOn: $picture.superResolution)
                    .disabled(!supportsSuperResolution)
                    .appSettingsHint(
                        supportsSuperResolution
                            ? "放大画面时使用 MetalFX 增强清晰度，可与帧生成、锐化和去色带同时开启。"
                            : "当前设备使用标准画面缩放。",
                        identifier: "picture-enhancement")
                AppSettingsToggle("去色带", isOn: $picture.debanding)
                    .appSettingsHint("减轻暗部与渐变中的色阶条带。", identifier: "picture-debanding")
                AppSettingsToggle("帧生成（实验）", isOn: $picture.frameInterpolation)
                    .disabled(!supportsFrameInterpolation)
                    .appSettingsHint(
                        supportsFrameInterpolation
                            ? "支持 720p / 1080p / 1440p 原帧与 30→60 / 60→120 FPS 轻量光流插帧，高分原帧与较低分中间帧可共存。"
                            : "当前设备使用串流原帧率。",
                        identifier: "picture-frame-interpolation")
                if picture.frameInterpolation {
                    AppSettingsPicker(
                        "中间帧分辨率", selection: $picture.frameInterpolationResolution,
                        selectedTitle: picture.frameInterpolationResolution.title
                    ) {
                        ForEach(MobileFrameInterpolationResolution.allCases) { option in
                            Text(LocalizedStringKey(option.title)).tag(option)
                        }
                    }
                    .appSettingsHint(
                        "仅控制中间帧计算分辨率，自动不超过串流原分辨率；60→120 FPS 推荐使用 720p 或 540p。",
                        identifier: "picture-frame-interpolation-resolution")
                }
                AppSettingsPicker(
                    "锐化", selection: $picture.sharpness,
                    selectedTitle: picture.sharpness == 0
                        ? "关闭" : picture.sharpness == 1 ? "柔和" : "清晰"
                ) {
                    Text("关闭").tag(0)
                    Text("柔和").tag(1)
                    Text("清晰").tag(3)
                }
            } header: {
                Text("画质增强")
            }
            .disabled(picture.compatibilityMode)
            Section {
                AppSettingsPicker(
                    "色彩风格",
                    selection: Binding(
                        get: { picture.colorPreset?.rawValue ?? "custom" },
                        set: {
                            if let preset = MobileColorPreset(rawValue: $0) {
                                picture.apply(preset)
                            }
                        }
                    ), selectedTitle: picture.colorPreset?.title ?? "自定义"
                ) {
                    ForEach(MobileColorPreset.allCases) {
                        Text(LocalizedStringKey($0.title)).tag($0.rawValue)
                    }
                    if picture.colorPreset == nil { Text("自定义").tag("custom") }
                }
                colorSlider("饱和度", value: $picture.saturation)
                colorSlider("对比度", value: $picture.contrast)
                colorSlider("亮度", value: $picture.brightness)
            } header: {
                Text("色彩")
            }
            .disabled(picture.compatibilityMode)
            Section {
                AppSettingsActionButton("恢复标准画面") { picture = MobilePicturePreferences() }
                if let onRestoreDefault {
                    AppSettingsActionButton("恢复应用默认画面", action: onRestoreDefault)
                }
                if let onSaveDefault {
                    AppSettingsActionButton("保存为下次串流默认画面", action: onSaveDefault)
                }
            }
        }
        .appPageToolbar("画面调节", showsBack: showsBack)
    }

    private var supportsSuperResolution: Bool {
        #if targetEnvironment(simulator)
            return false
        #else
            guard let device = MTLCreateSystemDefaultDevice() else { return false }
            return MTLFXSpatialScalerDescriptor.supportsDevice(device)
        #endif
    }

    private func colorSlider(_ title: String, value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent {
                Text("\(Int(value.wrappedValue))%")
            } label: {
                Text(LocalizedStringKey(title))
            }
            Slider(value: value, in: 0...200, step: 1)
                .frame(minHeight: 44).accessibilityLabel(Text(LocalizedStringKey(title)))
        }
    }
}

@MainActor
enum MobileInteractionFeedback {
    private static var lastFeedback = Date.distantPast
    static func play(_ preferences: MobilePreferences) {
        guard Date().timeIntervalSince(lastFeedback) >= 0.15 else { return }
        lastFeedback = Date()
        if preferences.uiHaptics { UISelectionFeedbackGenerator().selectionChanged() }
        if preferences.uiAudio { AudioServicesPlaySystemSound(1104) }
    }
}
