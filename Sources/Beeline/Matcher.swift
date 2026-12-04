import Foundation

struct Match {
    let client: ClientDef
    let score: Int
    let confident: Bool
    let evidence: String
}

/// Scores on-screen text against each client.
/// - keyword or client name found: +2 each
/// - abbreviation used as a post prefix ("AD:", "AD -", "AD_"): +3
/// - abbreviation as a standalone word: +1 (never confident on its own)
/// Confident = score of at least 2 and strictly ahead of every other client.
struct Matcher {
    let clients: [ClientDef]

    func match(_ text: String) -> Match? {
        let lower = text.lowercased()
        var scored: [(ClientDef, Int, String)] = []

        for c in clients {
            var score = 0
            var evidence = ""
            for k in c.keywords + [c.name] {
                let kl = k.lowercased().trimmingCharacters(in: .whitespaces)
                if kl.count >= 3, lower.contains(kl) {
                    score += 2
                    if evidence.isEmpty { evidence = k }
                }
            }
            if let a = c.abbr, !a.isEmpty {
                if text.contains(a + ":") || text.contains(a + " -") || text.contains(a + "_") {
                    score += 3
                    if evidence.isEmpty { evidence = a + ":" }
                } else if wordMatch(a, in: text) {
                    score += 1
                    if evidence.isEmpty { evidence = a }
                }
            }
            if score > 0 { scored.append((c, score, evidence)) }
        }

        scored.sort { $0.1 > $1.1 }
        guard let best = scored.first else { return nil }
        let second = scored.count > 1 ? scored[1].1 : 0
        return Match(client: best.0, score: best.1, confident: best.1 >= 2 && best.1 > second, evidence: best.2)
    }

    private func wordMatch(_ word: String, in text: String) -> Bool {
        let pattern = "(^|[^A-Za-z0-9])" + NSRegularExpression.escapedPattern(for: word) + "($|[^A-Za-z0-9])"
        return text.range(of: pattern, options: .regularExpression) != nil
    }
}
