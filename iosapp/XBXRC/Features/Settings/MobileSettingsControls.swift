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
    @EnvironmentObject private var settings: AppSettingsStore
    @Binding var picture: MobilePicturePreferences
    var videoContentMode: Binding<StreamingVideoContentMode>? = nil
    var onSaveDefault: (() -> Void)? = nil
    var onRestoreDefault: (() -> Void)? = nil
    var showsBack = true
    var onAdjustColor: (() -> Void)? = nil
    var onFeedback: ((String) -> Void)? = nil
    @State private var enhancementExpanded = false
    @State private var expandedPicker: String?

    var body: some View {
        if onAdjustColor != nil {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(sections: sections) { section in
                        VStack(alignment: .leading, spacing: 4) {
                            if !section.header.isEmpty {
                                section.header.appFont(.caption, weight: .semibold)
                                    .foregroundStyle(AppThemePalette.textSecondary)
                                    .padding(.horizontal, 4)
                            }
                            StreamingPictureRows { section.content }
                                .streamingOverlaySurface()
                        }
                    }
                }.padding(.bottom, 12)
            }.scrollBounceBehavior(.basedOnSize).appFont(.body)
        } else {
            AppSettingsForm { sections }.appPageToolbar("画面调节", showsBack: showsBack)
        }
    }

    @ViewBuilder private var sections: some View {
        Section {
            if let videoContentMode {
                picturePicker("画面比例", selection: videoContentMode,
                              options: StreamingVideoContentMode.allCases, title: \.title)
            }
            AppSettingsToggle("兼容显示", isOn: $picture.compatibilityMode)
                .appSettingsHint("使用原始画面，保留增强偏好", identifier: "picture-compatibility")
        } header: {
            Text("显示方式")
        }
        if onAdjustColor != nil {
            Section {
                VStack(spacing: 0) {
                    Button {
                        enhancementExpanded.toggle()
                        MobileInteractionFeedback.play(settings.mobile)
                    } label: {
                        HStack(spacing: 8) {
                            Text("画质增强")
                                .foregroundStyle(AppThemePalette.textPrimary)
                            Spacer()
                            Image(systemName: enhancementExpanded ? "chevron.up" : "chevron.down")
                                .font(.caption)
                                .foregroundStyle(AppThemePalette.textSecondary)
                        }
                        .padding(.horizontal, AppLayoutPolicy.rowInset)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(StreamingOverlayPressButtonStyle(scale: 0.98))
                    .accessibilityValue(enhancementExpanded ? Text("已展开") : Text("已收起"))
                    .accessibilityIdentifier("stream-picture-enhancement")
                    if enhancementExpanded {
                        Divider().opacity(0.45).padding(.horizontal, AppLayoutPolicy.rowInset)
                        StreamingPictureRows { enhancementRows }.tint(AppThemePalette.brandAccent)
                    }
                }
                .containerValue(\.appSettingsRowOwnsPadding, true)
            }
            .disabled(picture.compatibilityMode)
            .opacity(picture.compatibilityMode ? 0.45 : 1)
        } else {
            Section { enhancementRows } header: { Text("画质增强") }
                .disabled(picture.compatibilityMode)
                .opacity(picture.compatibilityMode ? 0.45 : 1)
        }
        Section {
            picturePicker(
                "色彩风格",
                selection: Binding(
                    get: { picture.colorPreset?.rawValue ?? "custom" },
                    set: {
                        if let preset = MobileColorPreset(rawValue: $0) {
                            picture.apply(preset)
                        }
                    }
                ),
                options: MobileColorPreset.allCases.map(\.rawValue) + (picture.colorPreset == nil ? ["custom"] : []),
                title: { MobileColorPreset(rawValue: $0)?.title ?? "自定义" })
            if let onAdjustColor {
                Button {
                    MobileInteractionFeedback.play(settings.mobile)
                    onAdjustColor()
                } label: {
                    HStack(spacing: 8) {
                        Text("色彩调节")
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(AppThemePalette.textSecondary)
                    }
                    .padding(.horizontal, AppLayoutPolicy.rowInset)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(StreamingOverlayPressButtonStyle(scale: 0.98))
                .containerValue(\.appSettingsRowOwnsPadding, true)
                .accessibilityIdentifier("stream-picture-color")
            } else {
                colorSlider("饱和度", value: $picture.saturation)
                colorSlider("对比度", value: $picture.contrast)
                colorSlider("亮度", value: $picture.brightness)
            }
        } header: {
            Text("色彩")
        }
        .disabled(picture.compatibilityMode)
        .opacity(picture.compatibilityMode ? 0.45 : 1)
        Section {
            AppSettingsActionButton("恢复标准画面") {
                picture = MobilePicturePreferences()
                onFeedback?("已恢复标准画面")
            }
            if let onRestoreDefault {
                AppSettingsActionButton("恢复应用默认画面", action: onRestoreDefault)
            }
            if let onSaveDefault {
                AppSettingsActionButton("保存为下次串流默认画面", action: onSaveDefault)
            }
        }
    }

    @ViewBuilder private var enhancementRows: some View {
        let supportsFrameInterpolation = StreamingFrameInterpolator.isSupported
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
            picturePicker("增强调度", selection: $picture.enhancementLatencyPolicy,
                          options: MobileEnhancementLatencyPolicy.allCases, title: \.title)
            .appSettingsHint(
                "帧生成按目标帧率预留固定延迟。低延迟预留一格，平衡两格，流畅优先三格。",
                identifier: "picture-enhancement-scheduling")
            picturePicker("中间帧分辨率", selection: $picture.frameInterpolationResolution,
                          options: MobileFrameInterpolationResolution.allCases, title: \.title)
            .appSettingsHint(
                "手动档固定分辨率，超时跳过该中间帧。自动档随播放节奏和负载调节。各档均以原帧分辨率为上限。",
                identifier: "picture-frame-interpolation-resolution")
        }
        picturePicker("锐化", selection: $picture.sharpness, options: [0, 1, 3]) {
            $0 == 0 ? "关闭" : $0 == 1 ? "柔和" : "清晰"
        }
    }

    @ViewBuilder private func picturePicker<Value: Hashable>(
        _ name: String, selection: Binding<Value>, options: [Value], title: @escaping (Value) -> String
    ) -> some View {
        let current = title(selection.wrappedValue)
        if onAdjustColor != nil {
            VStack(spacing: 0) {
                Button {
                    expandedPicker = expandedPicker == name ? nil : name
                    MobileInteractionFeedback.play(settings.mobile)
                } label: {
                    HStack(spacing: 8) {
                        Text(LocalizedStringKey(name))
                        Spacer()
                        Text(LocalizedStringKey(current)).appFont(.bodySmall)
                            .foregroundStyle(AppThemePalette.textSecondary)
                        Image(systemName: expandedPicker == name ? "chevron.up" : "chevron.down")
                            .font(.caption).foregroundStyle(AppThemePalette.textSecondary)
                    }
                    .padding(.horizontal, AppLayoutPolicy.rowInset)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(StreamingOverlayPressButtonStyle(scale: 0.98))
                .accessibilityHint(expandedPicker == name ? Text("收起选项") : Text("展开选项"))
                .accessibilityLabel(Text(LocalizedStringKey(name)))
                .accessibilityValue(Text(LocalizedStringKey(current)))
                .accessibilityIdentifier("settings-picker-\(name)")
                if expandedPicker == name {
                    VStack(spacing: 2) {
                        ForEach(options, id: \.self) { option in
                            let isSelected = selection.wrappedValue == option
                            Button {
                                selection.wrappedValue = option
                                expandedPicker = nil
                                MobileInteractionFeedback.play(settings.mobile)
                            } label: {
                                HStack(spacing: 8) {
                                    Text(LocalizedStringKey(title(option)))
                                        .foregroundStyle(
                                            isSelected ? AppThemePalette.textPrimary : AppThemePalette.textSecondary)
                                    Spacer()
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(AppThemePalette.brandAccent)
                                    }
                                }
                                .padding(.horizontal, AppLayoutPolicy.rowInset)
                                .frame(minHeight: 44)
                                .appFont(.bodySmall, weight: isSelected ? .medium : .regular)
                                .background {
                                    RoundedRectangle(cornerRadius: AppLayoutPolicy.rowRadius, style: .continuous)
                                        .fill(isSelected ? AppThemePalette.filterSelection : .clear)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(StreamingOverlayPressButtonStyle(scale: 0.98))
                            .accessibilityIdentifier("stream-picture-choice-\(name)-\(title(option))")
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 6)
                }
            }
            .containerValue(\.appSettingsRowOwnsPadding, true)
        } else {
            AppSettingsPicker(name, selection: selection, selectedTitle: current) {
                ForEach(options, id: \.self) { option in Text(LocalizedStringKey(title(option))).tag(option) }
            }
        }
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

private struct StreamingPictureRows<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group(subviews: content()) { subviews in
                ForEach(Array(subviews.enumerated()), id: \.offset) { index, row in
                    let ownsPadding = row.containerValues.appSettingsRowOwnsPadding
                    row
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, ownsPadding ? 0 : AppLayoutPolicy.rowInset)
                    if let hint = row.containerValues.appSettingsHintText {
                        Text(LocalizedStringKey(hint)).appFont(.caption)
                            .foregroundStyle(AppThemePalette.textSecondary)
                            .padding(.horizontal, AppLayoutPolicy.rowInset)
                            .padding(.bottom, 10)
                    }
                    if index < subviews.count - 1 {
                        Divider().opacity(0.45).padding(.horizontal, AppLayoutPolicy.rowInset)
                    }
                }
            }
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
