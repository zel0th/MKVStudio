import SwiftUI

/// The same status remains visible when import was initiated from another
/// section, without relying on pointer hover or displaying a made-up percentage.
struct ImportActivityIndicator: View {
    let fileName: String
    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text("Читаем дорожки…").font(.callout.weight(.medium)).fixedSize().layoutPriority(1)
            if !fileName.isEmpty {
                Text(fileName).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(fileName)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("workspace.import.activity")
    }
}
