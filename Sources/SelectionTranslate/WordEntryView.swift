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
                let senses = groupedSenses(entry.senses)
                translations(senses).onAppear(perform: onEntryShown)
                explanations(senses)
                detail("词形", entry.forms)
                detail("用法", entry.usage)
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

    private func translations(_ senses: [WordEntry.Sense]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionTitle("中文释义")
            ForEach(senses.indices, id: \.self) { index in
                let sense = senses[index]
                let startsGroup = index == 0 || sense.partOfSpeech != senses[index - 1].partOfSpeech
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(verbatim: startsGroup ? sense.partOfSpeech : "")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 56, alignment: .leading)
                    senseNumber(index)
                    Text(verbatim: sense.translations.joined(separator: "、"))
                        .font(.system(size: 16, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private func explanations(_ senses: [WordEntry.Sense]) -> some View {
        let indices = senses.indices.filter { index in
            nonempty(senses[index].definition) != nil || nonempty(senses[index].example) != nil
        }
        if !indices.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                sectionTitle("义项说明与例句")
                ForEach(indices, id: \.self) { index in
                    let sense = senses[index]
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        senseNumber(index)
                        VStack(alignment: .leading, spacing: 3) {
                            if let definition = nonempty(sense.definition) { Text(verbatim: definition) }
                            if let example = nonempty(sense.example) {
                                Text(verbatim: example).foregroundStyle(.secondary)
                                if let translation = nonempty(sense.exampleTranslation) {
                                    Text(verbatim: translation).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .font(.system(size: 13))
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func groupedSenses(_ senses: [WordEntry.Sense]) -> [WordEntry.Sense] {
        let parts = senses.map(\.partOfSpeech).reduce(into: [String]()) { parts, part in
            if !parts.contains(part) { parts.append(part) }
        }
        return parts.flatMap { part in senses.filter { $0.partOfSpeech == part } }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(verbatim: title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }

    private func senseNumber(_ index: Int) -> some View {
        Text("\(index + 1).")
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(minWidth: 16, alignment: .leading)
    }

    @ViewBuilder private func detail(_ label: String, _ value: String?) -> some View {
        if let value = nonempty(value) {
            VStack(alignment: .leading, spacing: 3) {
                sectionTitle(label)
                Text(verbatim: value).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func nonempty(_ value: String?) -> String? {
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}
