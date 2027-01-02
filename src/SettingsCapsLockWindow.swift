import Foundation

struct WindowPreferences {
    static let largeKey = "windowLargePercent"
    static let smallKey = "windowSmallPercent"
    static let primaryKey = "windowTilePrimaryPercent"
    static let selectionKey = "windowSelectBeforeTiling"
    static let sizes = Array(stride(from: 30, through: 100, by: 5))
    static let primaryWidths = Array(stride(from: 30, through: 80, by: 5))

    static let defaults = Self()
    static var current: Self { load(from: .standard) }

    private(set) var large = 80
    private(set) var small = 50
    private(set) var primary = 60
    private(set) var selectBeforeTiling = true

    static func validSizes(large: Int, small: Int) -> Bool {
        sizes.contains(large) && sizes.contains(small) && small < large
    }

    static func load(from store: UserDefaults) -> Self {
        var result = defaults
        let large = store.object(forKey: largeKey) as? Int ?? defaults.large
        let small = store.object(forKey: smallKey) as? Int ?? defaults.small
        if validSizes(large: large, small: small) {
            result.large = large
            result.small = small
        }
        let primary = store.integer(forKey: primaryKey)
        if primaryWidths.contains(primary) { result.primary = primary }
        if let select = store.object(forKey: selectionKey) as? Bool { result.selectBeforeTiling = select }
        return result
    }

    var primaryShare: CGFloat { CGFloat(primary) / 100 }
}

#if canImport(Sparkle)
import SwiftUI

struct CapsLockScreen<Content: View>: View {
    var brightness: Double = 1
    @ViewBuilder var content: Content

    var body: some View {
        let bezel = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Color.clear.background {
            if let lake = SettingsArtwork.lake {
                Image(nsImage: lake).resizable().scaledToFill()
            } else {
                Rectangle().fill(Color.blue.gradient)
            }
        }
        .overlay(Color.black.opacity((1 - brightness) * 0.85))
        .overlay { content }
        .clipShape(bezel)
        .overlay { bezel.strokeBorder(Color(white: 0.22), lineWidth: 3) }
    }
}

struct CapsLockWindowSettings: View {
    var resizeKey = "R"
    var tileKey = "G"
    @AppStorage(WindowPreferences.largeKey) private var large = WindowPreferences.defaults.large
    @AppStorage(WindowPreferences.smallKey) private var small = WindowPreferences.defaults.small
    @AppStorage(WindowPreferences.primaryKey) private var primary = WindowPreferences.defaults.primary
    @AppStorage(WindowPreferences.selectionKey) private var select = WindowPreferences.defaults.selectBeforeTiling

    var body: some View {
        HStack(spacing: 12) {
            preview("大窗口", large)
            preview("小窗口", small)
            preview("平铺主窗口", primary, tiled: true)
        }
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)

        Section("居中缩放 · CapsLock + \(resizeKey)") {
            Picker("大窗口宽高占比", selection: $large) {
                ForEach(WindowPreferences.sizes.filter { $0 > small }, id: \.self) { Text("\($0)%") }
            }
            Picker("小窗口宽高占比", selection: $small) {
                ForEach(WindowPreferences.sizes.filter { $0 < large }, id: \.self) { Text("\($0)%") }
            }
        }
        .onAppear {
            if !WindowPreferences.validSizes(large: large, small: small) {
                large = WindowPreferences.defaults.large
                small = WindowPreferences.defaults.small
            }
            if !WindowPreferences.primaryWidths.contains(primary) { primary = WindowPreferences.defaults.primary }
        }

        Section {
            Picker("平铺方式", selection: $select) {
                Text("先选择窗口").tag(true)
                Text("自动平铺").tag(false)
            }
            Picker("三窗口平铺时主窗口宽度", selection: $primary) {
                ForEach(WindowPreferences.primaryWidths, id: \.self) { Text("\($0)%") }
            }
        } header: {
            Text("平铺与恢复 · CapsLock + \(tileKey)")
        } footer: {
            Text(select ? "选择 1 到 4 个窗口后确认平铺，再按一次快捷键恢复。"
                 : "自动平铺当前显示器上的最多 4 个窗口，再按一次快捷键恢复。")
        }

        HStack {
            Spacer()
            Button("恢复窗口默认值") {
                large = WindowPreferences.defaults.large
                small = WindowPreferences.defaults.small
                primary = WindowPreferences.defaults.primary
                select = WindowPreferences.defaults.selectBeforeTiling
            }
            .disabled(large == WindowPreferences.defaults.large && small == WindowPreferences.defaults.small
                      && primary == WindowPreferences.defaults.primary && select == WindowPreferences.defaults.selectBeforeTiling)
        }
    }

    private func preview(_ title: String, _ percent: Int, tiled: Bool = false) -> some View {
        let ratio = min(1, max(0, CGFloat(percent) / 100))
        return VStack(spacing: 5) {
            CapsLockScreen {
                GeometryReader { proxy in
                    let size = proxy.size
                    if tiled {
                        HStack(spacing: 2) {
                            pane.frame(width: max(0, size.width - 2) * ratio)
                            VStack(spacing: 2) { pane; pane }
                        }
                    } else {
                        pane.frame(width: size.width * ratio, height: size.height * ratio)
                            .position(x: size.width / 2, y: size.height / 2)
                    }
                }.padding(4)
            }
            .aspectRatio(1.65, contentMode: .fit)
            Text("\(title) · \(percent)%").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }.frame(maxWidth: 185)
    }

    private var pane: some View {
        Color(nsColor: .windowBackgroundColor)
            .overlay(alignment: .top) { Color.primary.opacity(0.12).frame(height: 6) }
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
    }
}
#endif
