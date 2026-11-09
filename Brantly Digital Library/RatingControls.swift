import SwiftUI

struct StarRatingControl: View {
    @Binding var rating: Int

    var body: some View {
        HStack(spacing: 3) {
            ForEach(1...5, id: \.self) { value in
                Button {
                    rating = value
                } label: {
                    Image(systemName: value <= rating ? "star.fill" : "star")
                        .foregroundStyle(value <= rating ? .yellow : .secondary)
                }
                .buttonStyle(.plain)
                .help("Rate \(value) out of 5")
                .accessibilityLabel("\(value) star\(value == 1 ? "" : "s")")
                .accessibilityValue(value == rating ? "Selected" : "")
            }
            if rating > 0 {
                Button("Clear") { rating = 0 }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Rating")
    }
}

struct BookFlagPicker: View {
    @Binding var flag: BookFlag?

    var body: some View {
        HStack(spacing: 8) {
            Button { flag = nil } label: {
                Image(systemName: flag == nil ? "flag.slash.fill" : "flag.slash")
                    .foregroundStyle(flag == nil ? .primary : .secondary)
            }
            .help("No flag")
            .accessibilityLabel("No flag")
            ForEach(BookFlag.allCases) { choice in
                Button { flag = choice } label: {
                    Image(systemName: flag == choice ? "flag.fill" : "flag")
                        .foregroundStyle(choice.color)
                }
                .help("\(choice.rawValue) flag")
                .accessibilityLabel("\(choice.rawValue) flag")
                .accessibilityAddTraits(flag == choice ? .isSelected : [])
            }
        }
        .buttonStyle(.plain)
    }
}

extension BookFlag {
    var color: Color {
        switch self {
        case .red: .red
        case .yellow: .yellow
        case .green: .green
        }
    }
}
