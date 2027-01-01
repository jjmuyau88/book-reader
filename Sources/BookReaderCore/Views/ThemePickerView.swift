import SwiftUI

public struct ThemePickerView: View {
    @Binding public var theme: ReadingTheme
    @Binding public var invertPDFInDarkMode: Bool

    public init(theme: Binding<ReadingTheme>, invertPDFInDarkMode: Binding<Bool>) {
        self._theme = theme
        self._invertPDFInDarkMode = invertPDFInDarkMode
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Reading Theme")
                .font(.headline)

            HStack(spacing: 10) {
                ForEach(ReadingTheme.allCases) { option in
                    Button {
                        theme = option
                    } label: {
                        VStack(spacing: 6) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(option.swatchColor)
                                    .frame(width: 68, height: 46)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .stroke(
                                                theme == option ? Color.accentColor : Color.secondary.opacity(0.3),
                                                lineWidth: theme == option ? 2.5 : 1
                                            )
                                    )

                                Text("Aa")
                                    .font(.system(size: 16, weight: .semibold, design: .serif))
                                    .foregroundStyle(option.primaryTextColor)
                            }

                            Text(option.displayName)
                                .font(.caption)
                                .fontWeight(theme == option ? .semibold : .regular)
                                .foregroundStyle(theme == option ? .primary : .secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            if theme == .dark {
                Divider()
                Toggle(isOn: $invertPDFInDarkMode) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Dark PDF Pages")
                            .font(.subheadline)
                        Text("Invert white paper to dark mode while preserving colors")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
            }
        }
        .padding(16)
        .frame(width: 264)
    }
}
