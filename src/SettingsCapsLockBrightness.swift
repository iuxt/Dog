import Foundation

enum BrightnessPreferences {
    enum Step: Int, CaseIterable {
        case one = 1, two = 2, five = 5, ten = 10
    }

    static let stepKey = "brightnessStep"
    static let toastKey = "showBrightnessToast"
    static let defaultStep = Step.five

    static func step(for direction: String) -> Int {
        let value = Step(rawValue: UserDefaults.standard.integer(forKey: stepKey)) ?? defaultStep
        return direction == "up" ? value.rawValue : -value.rawValue
    }

    static var showToast: Bool {
        UserDefaults.standard.object(forKey: toastKey) as? Bool ?? true
    }
}

#if canImport(Sparkle)
import SwiftUI

struct CapsLockBrightnessSettings: View {
    var downKey = "F1"
    var upKey = "F2"
    @AppStorage(BrightnessPreferences.stepKey) private var step = BrightnessPreferences.defaultStep
    @AppStorage(BrightnessPreferences.toastKey) private var showToast = true
    @State private var preview = 65

    var body: some View {
        VStack(spacing: 12) {
            CapsLockScreen(brightness: Double(preview) / 100) {
                if showToast {
                    VStack(spacing: 7) {
                        HStack {
                            Image(systemName: "sun.max.fill")
                            Text("亮度")
                            Spacer()
                            Text("\(preview)%").font(.headline.monospacedDigit())
                        }
                        ProgressView(value: Double(preview), total: 100).tint(.white)
                    }
                    .foregroundStyle(.white).padding(12).frame(width: 156)
                    .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 12))
                    .padding(.bottom, 14).frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
            .frame(width: 220, height: 132).accessibilityHidden(true)
            HStack(spacing: 12) {
                Button { preview = max(0, preview - step.rawValue) } label: {
                    Label(downKey, systemImage: "minus")
                }
                .accessibilityLabel("降低预览亮度").help("模拟 CapsLock + " + downKey).disabled(preview == 0)
                Text("预览 \(preview)%").monospacedDigit().frame(width: 75)
                Button { preview = min(100, preview + step.rawValue) } label: {
                    Label(upKey, systemImage: "plus")
                }
                .accessibilityLabel("提高预览亮度").help("模拟 CapsLock + " + upKey).disabled(preview == 100)
            }.labelStyle(.titleAndIcon)
        }.frame(maxWidth: .infinity)

        Section {
            Picker("每次调节", selection: $step) {
                ForEach(BrightnessPreferences.Step.allCases, id: \.self) { Text("\($0.rawValue) 个百分点") }
            }
            Toggle("显示亮度浮层", isOn: $showToast)
        } header: {
            Text("外接显示器亮度 · CapsLock + \(downKey) / \(upKey)")
        } footer: {
            Text("需要搭载 Apple 芯片的 Mac 和支持 DDC/CI 的外接显示器。连接多台外接屏时，调节鼠标所在的外接屏。")
        }

        HStack {
            Spacer()
            Button("恢复亮度默认值") {
                step = BrightnessPreferences.defaultStep
                showToast = true
            }.disabled(step == BrightnessPreferences.defaultStep && showToast)
        }
    }
}
#endif
