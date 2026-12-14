#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI

enum AppTextColorMode: String, CaseIterable, Identifiable {
    case adaptive
    case custom

    var id: Self { self }
    var label: String {
        switch self {
        case .adaptive: "Adaptive (Recommended)"
        case .custom: "Custom"
        }
    }
}

struct AppTextColorModifier: ViewModifier {
    @AppStorage("appTextColorMode") private var mode = AppTextColorMode.adaptive.rawValue
    @AppStorage("appTextColorRed") private var red = 0.15
    @AppStorage("appTextColorGreen") private var green = 0.15
    @AppStorage("appTextColorBlue") private var blue = 0.15
    @AppStorage("appTextColorOpacity") private var opacity = 1.0

    private var textColor: Color {
        guard AppTextColorMode(rawValue: mode) == .custom else { return .primary }
        return Color(red: red, green: green, blue: blue, opacity: opacity)
    }

    func body(content: Content) -> some View {
        content.foregroundStyle(textColor)
    }
}

struct AppAppearanceSettingsView: View {
    @AppStorage("appTextColorMode") private var mode = AppTextColorMode.adaptive.rawValue
    @AppStorage("appTextColorRed") private var red = 0.15
    @AppStorage("appTextColorGreen") private var green = 0.15
    @AppStorage("appTextColorBlue") private var blue = 0.15
    @AppStorage("appTextColorOpacity") private var opacity = 1.0
    @AppStorage(FileImporter.lookUpKey) private var lookUpMetadataOnImport = true
    @AppStorage(ReadingPaper.storageKey) private var paper = ReadingPaper.white

    private var customColor: Binding<Color> {
        Binding(
            get: { Color(red: red, green: green, blue: blue, opacity: opacity) },
            set: { newValue in
                #if os(macOS)
                guard let converted = NSColor(newValue).usingColorSpace(.deviceRGB) else { return }
                red = converted.redComponent
                green = converted.greenComponent
                blue = converted.blueComponent
                opacity = converted.alphaComponent
                #else
                var components: (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
                guard UIColor(newValue).getRed(&components.0, green: &components.1, blue: &components.2, alpha: &components.3) else { return }
                (red, green, blue, opacity) = (components.0, components.1, components.2, components.3)
                #endif
            }
        )
    }

    var body: some View {
        Form {
            Section("Text appearance") {
                Picker("Text color", selection: $mode) {
                    ForEach(AppTextColorMode.allCases) { option in
                        Text(option.label).tag(option.rawValue)
                    }
                }
                #if os(macOS)
                .pickerStyle(.radioGroup)
                #else
                .pickerStyle(.inline)
                #endif

                if mode == AppTextColorMode.custom.rawValue {
                    ColorPicker("Custom text color", selection: customColor, supportsOpacity: false)
                    Text("Custom colors apply to primary app text. Secondary labels, warnings, flags, and other semantic colors remain adaptive.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Adaptive text follows the system appearance and automatically changes for Light and Dark Mode.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Text("The quick brown fox jumps over the lazy dog.")
                    .font(.title3)
                    .foregroundStyle(mode == AppTextColorMode.custom.rawValue ? customColor.wrappedValue : .primary)
                    .padding(.vertical, 8)
            }
            Section("Reading") {
                Picker("Paper", selection: $paper) {
                    ForEach(ReadingPaper.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(paper.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Import automation") {
                Toggle("Automatically find metadata for new imports", isOn: $lookUpMetadataOnImport)
                Text("When importing one file or a batch, the app extracts embedded metadata and looks up DOI, ISBN, PubMed, or arXiv identifiers for PDF, EPUB, and KEPUB files. A failed lookup never prevents the file from being imported.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            #if os(iOS)
            Section {
                NavigationLink("Acknowledgements") {
                    AcknowledgementsView().navigationTitle("Acknowledgements")
                }
            }
            #endif
        }
        .formStyle(.grouped)
        #if os(macOS)
        .frame(width: 500, height: 530)
        #endif
    }
}

#if os(iOS)
/// Settings and acknowledgements in one sheet, since iPadOS has no Settings scene or Help menu.
struct IPadSettingsView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            AppAppearanceSettingsView()
                .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
#endif
