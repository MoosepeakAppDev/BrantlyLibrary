import SwiftUI
import PDFKit

nonisolated enum SmartRuleField: String, Codable, CaseIterable, Identifiable {
    case text = "Text contains"
    case kind = "Reference type is"
    case unread = "Is unread"
    case stage = "Reading stage is"
    case collection = "Is in collection"
    case tag = "Has tag"
    case annotated = "Has PDF annotations"
    case hasNotes = "Has research notes"
    case missingDOI = "Is missing a DOI"
    case missingYear = "Is missing a year"
    case format = "File format is"
    case rating = "Rating is at least"
    case addedWithin = "Added within days"
    var id: Self { self }
    var needsValue: Bool { ![.unread, .annotated, .hasNotes, .missingDOI, .missingYear].contains(self) }
}

nonisolated struct SmartRule: Codable, Hashable, Identifiable {
    var id = UUID()
    var field: SmartRuleField = .text
    var value = ""
    /// Inverts the rule, e.g. "is not in collection".
    var negated = false
}

nonisolated struct SmartRuleSet: Codable, Hashable {
    var rules: [SmartRule] = []
    var matchAll = true

    var isEmpty: Bool { rules.isEmpty }
    var usesAnnotations: Bool { rules.contains { $0.field == .annotated } }

    /// - Parameters:
    ///   - collection: The collection chosen in the workspace; "Is unread" and "Reading stage"
    ///     use its reading stages, or any collection when none is chosen.
    ///   - annotated: Sources whose PDFs contain annotations, or nil while still checking.
    func matches(_ book: Book, collection: String, annotated: Set<UUID>?) -> Bool {
        guard !rules.isEmpty else { return true }
        let results = rules.map { rule in evaluate(rule, book, collection: collection, annotated: annotated) != rule.negated }
        return matchAll ? results.allSatisfy { $0 } : results.contains(true)
    }

    private func evaluate(_ rule: SmartRule, _ book: Book, collection: String, annotated: Set<UUID>?) -> Bool {
        let value = rule.value.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = book.research
        let stages = collection.isEmpty ? Array(r.projects.values) : r.projects[collection].map { [$0] } ?? []
        switch rule.field {
        case .text:
            guard !value.isEmpty else { return true }
            return ([book.title, book.author, book.description ?? "", book.series ?? "", book.publisher ?? "",
                     r.container, r.doi, r.notes, r.question, r.framework, r.methods, r.population, r.findings,
                     r.limitations, r.interpretation] + book.tags)
                .contains { $0.localizedStandardContains(value) }
        case .kind: return r.kind.rawValue == value
        case .unread:
            return collection.isEmpty ? book.lastOpenDate == nil : stages.contains { $0 == .inbox || $0 == .toRead }
        case .stage: return stages.contains { $0.rawValue == value }
        case .collection: return r.projects[value] != nil
        case .tag: return book.tags.contains { $0.localizedCaseInsensitiveCompare(value) == .orderedSame }
        case .annotated: return annotated?.contains(book.id) ?? false
        case .hasNotes:
            return ![r.notes, r.findings, r.interpretation, r.question].allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
        case .missingDOI: return CrossrefService.normalizedDOI(r.doi) == nil
        case .missingYear: return (book.publicationDateText ?? "").range(of: #"\b[12]\d{3}\b"#, options: .regularExpression) == nil
        case .format: return book.format.rawValue == value
        case .rating: return (book.rating ?? 0) >= (Int(value) ?? 0)
        case .addedWithin:
            guard let days = Double(value) else { return true }
            return book.addedDate >= Date().addingTimeInterval(-days * 86_400)
        }
    }

    var summary: String {
        rules.map { rule in
            let field = (rule.negated ? "not " : "") + rule.field.rawValue.lowercased()
            return rule.field.needsValue ? "\(field) “\(rule.value)”" : field
        }.joined(separator: matchAll ? " and " : " or ")
    }
}

extension ResearchDocumentIndex {
    /// Primary sources where the main PDF or any alternate version has annotations.
    func annotatedSources(_ books: [Book]) async -> Set<UUID> {
        var result: Set<UUID> = []
        for primary in books {
            if Task.isCancelled { break }
            files: for file in [primary] + primary.alternateDocuments.map({ $0.book(relativeTo: primary) }) where file.hasFile && file.format == .pdf {
                guard let pdf = PDFDocument(url: URL(fileURLWithPath: file.filePath)) else { continue }
                for index in 0..<pdf.pageCount {
                    if let page = pdf.page(at: index), !Self.annotationGroups(on: page).isEmpty {
                        result.insert(primary.id)
                        break files
                    }
                }
            }
            await Task.yield()
        }
        return result
    }
}

/// Builds a rule set, e.g. "Reference type is Journal article" and "Is unread" and "Text contains leadership".
struct SmartRulesEditor: View {
    @Environment(LibraryManager.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Binding var ruleSet: SmartRuleSet

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Smart collection rules").font(.title3.bold())
            Picker("Show sources matching", selection: $ruleSet.matchAll) {
                Text("all rules").tag(true)
                Text("any rule").tag(false)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 360)
            ForEach($ruleSet.rules) { $rule in
                HStack {
                    Toggle("Not", isOn: $rule.negated).checkboxToggleStyle()
                    Picker("Rule", selection: $rule.field) {
                        ForEach(SmartRuleField.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 200)
                    .onChange(of: rule.field) { _, _ in rule.value = defaultValue(for: rule.field) }
                    valueEditor($rule)
                    Spacer()
                    Button { ruleSet.rules.removeAll { $0.id == rule.id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove rule")
                }
            }
            Button("Add rule", systemImage: "plus") { ruleSet.rules.append(SmartRule()) }
            Text("“Is unread” and “Reading stage” use the collection chosen in the workspace, or any collection when none is chosen. Annotation rules read each PDF, which may take a moment.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Clear all", role: .destructive) { ruleSet = SmartRuleSet() }.disabled(ruleSet.isEmpty)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 640)
        .onAppear { if ruleSet.isEmpty { ruleSet.rules.append(SmartRule()) } }
        // Rules left without a value would match everything; drop them.
        .onDisappear { ruleSet.rules.removeAll { $0.field.needsValue && $0.value.trimmingCharacters(in: .whitespaces).isEmpty } }
    }

    @ViewBuilder
    private func valueEditor(_ rule: Binding<SmartRule>) -> some View {
        switch rule.wrappedValue.field {
        case .kind:
            choice(rule, ReferenceKind.allCases.map(\.rawValue))
        case .stage:
            choice(rule, ReadingStage.allCases.map(\.rawValue))
        case .collection:
            choice(rule, library.projectNames)
        case .format:
            choice(rule, BookFormat.allCases.map(\.rawValue))
        case .tag:
            choice(rule, Array(Set(library.books.flatMap(\.tags))).sorted())
        case .rating:
            Stepper("\(Int(rule.wrappedValue.value) ?? 0) / 5", value: Binding(
                get: { Int(rule.wrappedValue.value) ?? 0 }, set: { rule.wrappedValue.value = String($0) }), in: 0...5)
        case .addedWithin:
            TextField("Days", text: rule.value).frame(width: 80)
        case .text:
            TextField("Word or phrase", text: rule.value)
        default:
            EmptyView()
        }
    }

    private func choice(_ rule: Binding<SmartRule>, _ options: [String]) -> some View {
        Picker("Value", selection: rule.value) {
            if !options.contains(rule.wrappedValue.value) { Text("Choose…").tag(rule.wrappedValue.value) }
            ForEach(options, id: \.self) { Text($0).tag($0) }
        }
        .labelsHidden()
        .frame(maxWidth: 220)
    }

    private func defaultValue(for field: SmartRuleField) -> String {
        switch field {
        case .kind: ReferenceKind.article.rawValue
        case .stage: ReadingStage.toRead.rawValue
        case .format: BookFormat.pdf.rawValue
        case .rating: "3"
        case .addedWithin: "30"
        default: ""
        }
    }
}
