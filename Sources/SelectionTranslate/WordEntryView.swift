import SwiftUI
import TranslationCore

struct WordEntryView: View {
    let word: String
    let entry: WordEntry?
    let onEntryShown: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: word)
                    .font(.system(size: 28, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                if let entry {
                    HStack(spacing: 14) {
                        pronunciation("英", entry.britishIPA)
                        pronunciation("美", entry.americanIPA)
                    }
                    if let base = nonempty(entry.baseForm), base.caseInsensitiveCompare(word) != .orderedSame {
                        Text("原形  \(base)").font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                }
            }
            if let entry {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(entry.senses.indices, id: \.self) { index in
                        sense(entry.senses[index])
                    }
                    detail("词形", entry.forms)
                    detail("用法", entry.usage)
                }
                .onAppear(perform: onEntryShown)
            }
        }
        .font(.system(size: 14))
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    @ViewBuilder private func pronunciation(_ label: String, _ value: String?) -> some View {
        if let value = nonempty(value) {
            HStack(spacing: 5) {
                Text(verbatim: label).foregroundStyle(.secondary)
                Text(verbatim: value)
            }
            .font(.system(size: 13))
        }
    }

    private func sense(_ sense: WordEntry.Sense) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let part = nonempty(sense.partOfSpeech) {
                Text(verbatim: part).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.accentColor)
            }
            Text(verbatim: sense.definition)
                .fontWeight(.medium)
                .fixedSize(horizontal: false, vertical: true)
            if let example = nonempty(sense.example) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: example)
                    if let translation = nonempty(sense.exampleTranslation) { Text(verbatim: translation) }
                }
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func detail(_ label: String, _ value: String?) -> some View {
        if let value = nonempty(value) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: label).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Text(verbatim: value).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func nonempty(_ value: String?) -> String? {
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}
