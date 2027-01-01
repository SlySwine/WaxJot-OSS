import SwiftUI
import UIKit

struct AccentPicker: View {
    @EnvironmentObject private var store: RecorderStore
    @State private var preview: WaxAccent?
    @State private var changing = false
    @State private var offerRestore = false
    @State private var error: String?
    private var choice: WaxAccent { preview ?? store.accent }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    WaxSeal()
                        .fill(choice.color, style: FillStyle(eoFill: true))
                        .frame(width: 42, height: 42)
                        .frame(width: 62, height: 62)
                        .background(Color(white: 0.052), in: RoundedRectangle(cornerRadius: 15))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Accent color").font(.headline)
                        Text(choice.name).foregroundStyle(choice.color)
                    }
                    Spacer(minLength: 0)
                    if changing { ProgressView() }
                }
                LazyVGrid(columns: Array(repeating: .init(.flexible(minimum: 44)), count: 4), spacing: 8) {
                    ForEach(WaxAccent.presets) { swatch in
                        let selected = choice == swatch
                        Button {
                            error = nil
                            preview = swatch
                        } label: {
                            Circle()
                                .fill(swatch.color)
                                .frame(width: 33, height: 33)
                                .overlay {
                                    if selected {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.black)
                                            .font(.system(size: 15, weight: .heavy))
                                        Circle().stroke(swatch.color, lineWidth: 1.5).padding(-4)
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(changing)
                        .accessibilityLabel(swatch.name)
                        .accessibilityHint("Preview this icon and accent")
                        .accessibilityIdentifier("accent." + swatch.name.lowercased())
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                if choice != store.accent {
                    Button {
                        apply(choice)
                    } label: {
                        Text("Apply color")
                            .font(.headline).foregroundStyle(.black)
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .background(choice.color, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("applyAccent")
                    .disabled(changing)
                }
                if offerRestore, choice == store.accent, !changing {
                    Button("Match Home Screen icon") { apply(store.accent) }
                        .accessibilityHint("Restore the iPhone icon for the saved color.")
                        .accessibilityIdentifier("restoreAccentIcon")
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.footnote).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 4)
            .task(id: store.accent) {
                offerRestore = false
                // Only check while Appearance is visible. An iOS update can
                // reset the icon. Never change it without a user action.
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                let app = UIApplication.shared
                guard !Task.isCancelled, app.supportsAlternateIcons, !changing else { return }
                offerRestore = app.alternateIconName != store.accent.iconName
            }
        } header: {
            Text("Appearance")
        } footer: {
            let icon = Bundle.main.object(forInfoDictionaryKey: "WaxJotWatchIcon") as? String
            let gridColor = icon == "WaxWhite" ? "white" : WaxAccent(iconName: icon).name.lowercased()
            Text("Your color applies to both apps, the iPhone icon and supported watch faces. The Watch app icon stays \(gridColor).")
        }
    }

    private func apply(_ value: WaxAccent) {
        guard !changing else { return }
        let application = UIApplication.shared
        guard application.supportsAlternateIcons else {
            error = "Icon changes aren’t available on this iPhone. Your current color was kept."
            return
        }
        changing = true
        error = nil
        Task { @MainActor in
            defer { changing = false }
            do {
                if application.alternateIconName != value.iconName {
                    try await application.setAlternateIconName(value.iconName)
                }
                store.chooseAccent(value)
                offerRestore = false
                preview = nil
            } catch {
                self.error = "The iPhone icon couldn’t change. Your current color was kept. Try again."
            }
        }
    }
}
