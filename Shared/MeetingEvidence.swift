import Foundation

/// Rules for citations that can be checked without a language model.
enum MeetingEvidence {
    static func words(_ string: String) -> [String] {
        string.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    static func cites(_ phrase: String, in source: String) -> Bool {
        let evidence = words(phrase)
        guard !evidence.isEmpty else { return false }
        return " \(words(source).joined(separator: " ")) ".contains(" \(evidence.joined(separator: " ")) ")
    }

    static func source(line: Int, evidence: String, in page: [Quote]) -> Quote? {
        guard line > 0, line <= page.count else { return nil }
        let source = page[line - 1]
        guard cites(evidence, in: source.text),
              words(evidence).count >= min(3, words(source.text).count) else { return nil }
        return source
    }

    private static func amounts(_ string: String) -> Set<String> {
        let tokens = string.split { !$0.isNumber && !".,:/+-–%$€£¥₹₩".contains($0) }
        return Set(tokens.compactMap { token in
            let value = String(token).trimmingCharacters(in: CharacterSet(charactersIn: ".,:/"))
            return value.contains(where: \.isNumber) ? value : nil
        })
    }

    // Bosnian dates change case after "do" (by), "od" (from) and "umjesto"
    // (instead of). Keep the verbatim spelling for actual source citations.
    private static let day: [String: Int] = {
        let names = [
            ["monday", "lunes", "ponedjeljak", "ponedjeljka", "ponedeljak", "ponedeljka"],
            ["tuesday", "martes", "utorak", "utorka"],
            ["wednesday", "miércoles", "miercoles", "srijeda", "srijedu", "srijede", "sreda", "sredu", "srede"],
            ["thursday", "jueves", "četvrtak", "četvrtka", "cetvrtak", "cetvrtka"],
            ["friday", "viernes", "petak", "petka"],
            ["saturday", "sábado", "sabado", "subota", "subotu", "subote"],
            ["sunday", "domingo", "nedjelja", "nedjelju", "nedjelje", "nedelja", "nedelju", "nedelje"]
        ]
        return Dictionary(uniqueKeysWithValues: names.enumerated().flatMap { index, names in
            names.map { ($0, index) }
        })
    }()

    private static let moving: Set<String> = [
        "moved", "changed", "rescheduled", "shifted", "postponed", "pushed",
        "cambio", "cambió", "cambiamos", "aplazamos", "aplazó", "pasamos", "pasó",
        "pomjeren", "pomjerena", "pomjerili", "pomjeramo", "prebačen", "prebačena", "prebacili"
    ]
    private static let corrections: Set<String> = [
        "correction", "corrected", "rectifico", "corrección", "correccion", "corrijo",
        "ispravka", "ispravljam", "instead", "umjesto", "umesto"
    ]

    private struct Days {
        var stated: Set<Int> = []
        var rejected: Set<Int> = []

        init(_ tokens: [String]) {
            for (index, token) in tokens.enumerated() {
                guard let number = day[token] else { continue }
                let before = tokens[..<index].suffix(8)
                let context = before.filter { !["the", "on", "by", "of", "for", "el", "de", "del", "para", "u", "do", "za"].contains($0) }
                let negative = ["not", "no", "ne", "instead", "umjesto", "umesto"].contains(context.last ?? "")
                let contrast = ["rather than", "en lugar", "en vez"].contains(context.suffix(2).joined(separator: " "))
                // "From Thursday to Friday" can also be an interval. Only a
                // stated move withdraws the first date.
                let moved = ["from", "del", "de", "sa", "s", "od"].contains(before.last ?? "")
                    && before.contains(where: moving.contains)
                    && ["to", "al", "a", "na"].contains(tokens.dropFirst(index + 1).first ?? "")
                    && tokens.dropFirst(index + 2).prefix(2).contains(where: { day[$0] != nil })
                if negative || contrast || moved {
                    rejected.insert(number)
                } else {
                    stated.insert(number)
                }
            }
        }
    }

    static func isCorrection(_ text: String) -> Bool {
        let tokens = words(text)
        return tokens.contains(where: corrections.contains) || !Days(tokens).rejected.isEmpty
    }

    /// Interpret common explicit approval statements in either direction.
    /// Leave questions and bare mentions of a review process unresolved.
    static func approval(in text: String) -> Bool? {
        let tokens = words(text)
        guard !text.contains("?"),
              let approval = tokens.firstIndex(where: { term in
                  ["approved", "approve", "aprobado", "aprobada", "odobreno", "odobrena", "odobren"].contains(term)
              }) else { return nil }
        let before = tokens[..<approval].suffix(5)
        let context = Set(before)
        guard context.isDisjoint(with: ["report", "say", "claim", "if", "whether", "could", "would", "should",
                                        "please", "pending", "proposed", "may", "might", "si", "cuando", "digan",
                                        "ako", "li", "bi", "bude", "recite"]) else { return nil }
        return context.isDisjoint(with: ["not", "never", "no", "t", "nije", "nisu", "ne", "nemojte", "nismo", "nisam"])
    }

    /// Guard against detected reversals of an explicit approval or corrected
    /// weekday. These checks cover common forms and cannot prove a translation.
    static func supports(_ claim: String, source: String) -> Bool {
        guard !claim.isEmpty, claim.count <= 360, !claim.contains(where: \.isNewline),
              amounts(claim).isSubset(of: amounts(source)) else { return false }
        let original = words(source)
        let output = words(claim)
        let wanted = Days(output)
        let actual = Days(original)
        guard wanted.stated.isSubset(of: actual.stated), wanted.rejected.isSubset(of: actual.rejected) else {
            return false
        }
        if let asserted = approval(in: claim), approval(in: source) != asserted {
            return false
        }
        return true
    }

    /// The English task may omit the weekday because it has a separate due
    /// field. Translate a bare weekday only when exactly one date is supported.
    static func supportsDeadline(_ due: String, source: String, claim: String) -> Bool {
        guard due.count <= 90, !source.contains("?"), supports(due, source: source) else { return false }
        let tokens = words(due)
        let requested = Days(tokens)
        guard requested.rejected.isEmpty else { return false }
        if requested.stated.isEmpty {
            return cites(due, in: source) || (!amounts(due).isEmpty && cites(due, in: claim))
        }
        let actual = Days(words(source))
        let described = Days(words(claim))
        guard requested.stated.count == 1, requested.stated.isDisjoint(with: actual.rejected),
              actual.stated.count == 1 || described.stated == requested.stated,
              described.stated.isEmpty || described.stated == requested.stated,
              requested.stated.isDisjoint(with: described.rejected) else { return false }
        if cites(due, in: source) { return true }
        return tokens.count == 1 && actual.stated == requested.stated
    }

    // Require the entire remaining subject to match. A shared verb, generic
    // deadline or speaker cannot cancel a different project's commitment.
    private struct Deadline: Hashable {
        let subject: [String]
        let speaker: String?
        let weekday: Int

        private static let grammar: Set<String> = [
            "i", "ll", "we", "will", "shall", "the", "a", "on", "of", "by", "from", "to", "for",
            "send", "is", "was", "due", "deadline", "not", "rather", "than",
            "el", "la", "del", "de", "al", "para", "en", "lugar", "vez", "no", "se", "sino", "enviaré", "enviare", "enviaremos",
            "ću", "cu", "ćemo", "cemo", "poslati", "je", "smo", "u", "do", "od", "sa", "s", "na", "za", "ne", "nego", "rok"
        ]
        private static let equivalent = [
            "quotation": "quote", "cotización": "quote", "cotizacion": "quote", "ponudu": "quote", "ponuda": "quote",
            "proveedor": "supplier", "dobavljača": "supplier", "dobavljaca": "supplier",
            "informe": "report", "izvještaj": "report", "izvjestaj": "report",
            "proyecto": "project", "projekat": "project", "projekta": "project"
        ]

        init?(_ quote: Quote, tokens: [String], weekday: Int) {
            // A price may appear only in the first mention. Keep other numbers
            // so e.g. Project 2 can never replace Project 1.
            let prices = Set(amounts(quote.text).filter { amount in
                amount.contains { "$€£¥₹₩".contains($0) }
            }.flatMap(words))
            let terms = tokens.enumerated().compactMap { index, token -> String? in
                // A short project code can look like a preposition or part of a price.
                if index > 0, ["project", "proyecto", "projekat", "projekta"].contains(tokens[index - 1]),
                   token.count == 1 || token.first?.isNumber == true { return token }
                guard day[token] == nil, !Self.grammar.contains(token), !moving.contains(token),
                      !corrections.contains(token), !prices.contains(token) else { return nil }
                return Self.equivalent[token] ?? token
            }
            guard !terms.isEmpty else { return nil }
            self.subject = terms.sorted()
            self.speaker = quote.speaker
            self.weekday = weekday
        }
    }

    /// Build once per transcript. A corrected date invalidates only an earlier
    /// assertion of the old date, leaving other facts such as prices intact.
    struct Corrections {
        private var withdrawn: [Deadline: TimeInterval] = [:]

        init(_ transcript: [Quote]) {
            for line in transcript where line.offset.isFinite && line.offset >= 0 && !line.text.contains("?") {
                let tokens = words(line.text)
                let dates = Days(tokens)
                guard dates.stated.count == 1, dates.rejected.count == 1,
                      let prior = dates.rejected.first, !dates.stated.contains(prior),
                      let key = Deadline(line, tokens: tokens, weekday: prior) else { continue }
                withdrawn[key] = max(withdrawn[key] ?? 0, line.offset)
            }
        }

        func supersedes(_ claim: String, source: Quote) -> Bool {
            guard !withdrawn.isEmpty, claim.count <= 360 else { return false }
            let dates = Days(words(claim))
            let tokens = words(source.text)
            guard dates.stated.count == 1, let prior = dates.stated.first,
                  Days(tokens).stated == dates.stated,
                  let key = Deadline(source, tokens: tokens, weekday: prior),
                  let time = withdrawn[key] else { return false }
            return source.offset < time
        }
    }

    static func replaces(_ earlier: Quote, claim: String, with later: Quote, correction: String) -> Bool {
        let replacement = Days(words(correction))
        guard !replacement.stated.isEmpty, replacement.stated == Days(words(later.text)).stated else { return false }
        return Corrections([later]).supersedes(claim, source: earlier)
    }

    /// A text jump accepts a timestamp. If two quotes share a timestamp it
    /// cannot distinguish them, so don't guess which excerpt was intended.
    static func uniqueOffsets(in transcript: [Quote]) -> Set<TimeInterval> {
        var unique: Set<TimeInterval> = []
        var ambiguous: Set<TimeInterval> = []
        for quote in transcript where quote.offset.isFinite && quote.offset >= 0 {
            if !unique.insert(quote.offset).inserted { ambiguous.insert(quote.offset) }
        }
        return unique.subtracting(ambiguous)
    }
}
