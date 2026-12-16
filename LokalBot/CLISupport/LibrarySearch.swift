import Foundation

enum LibraryInputPolicy {
    static let maximumMeetingCount = 1_000
    static let maximumSearchHits = 500
    static let maximumQueryCharacters = 4_096
    static let maximumQuestionCharacters = 16_384

    static func localDay(_ value: String, calendar: Calendar = .current) -> Date? {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              let parsed = calendar.date(from: DateComponents(
                calendar: calendar, timeZone: calendar.timeZone,
                year: year, month: month, day: day)) else { return nil }
        let components = calendar.dateComponents([.year, .month, .day], from: parsed)
        guard components.year == year, components.month == month, components.day == day else {
            return nil
        }
        return calendar.startOfDay(for: parsed)
    }
}

enum LibrarySearch {
    static let defaultLimit = 50
    static let maximumTranscriptHitsPerMeeting = 5

    private struct Candidate {
        var hit: SessionFormatter.SearchHit
        var meeting: Int
        var kind: Int
        var position: Int
        var matched: [String]
        var exact: Bool
        var start: TimeInterval?
    }

    static func hits(
        query: String,
        limit: Int = defaultLimit,
        meetings: [Meeting]? = nil,
        transcriptHitsPerMeeting: Int? = maximumTranscriptHitsPerMeeting,
        requireAllWords: Bool = true
    ) throws -> [SessionFormatter.SearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let quoted = trimmed.count > 2 && trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"")
        let phrase = folded(quoted ? String(trimmed.dropFirst().dropLast()) : trimmed)
        guard !phrase.isEmpty else { return [] }
        let terms = quoted ? [phrase] : searchTerms(phrase)
        let all = try meetings ?? SessionLookup.loadAllMeetings()
        let root = SessionLookup.storageRootURL
        var prefilter = LibrarySearchPrefilter(terms: terms)
        let byteNeedle = byteSearchApplies(to: phrase) || terms.contains { byteSearchApplies(to: $0) }

        var candidates: [Candidate] = []
        var coverage: [Int: Set<String>] = [:]
        func consider(_ text: String, meeting index: Int, kind: Int, position: Int, start: TimeInterval? = nil,
                      hit: (String) -> SessionFormatter.SearchHit?) {
            if prefilter?.mayMatch(text) == false { return }
            let haystack = folded(text)
            let byteSearch = byteNeedle && byteSearchApplies(to: haystack)
            let matched = terms.filter { wordRange(of: $0, in: haystack, byteSearch: byteSearch, options: []) != nil }
            guard let first = matched.first else { return }
            let exact = occurrence(of: phrase, in: haystack, from: haystack.startIndex, byteSearch: byteSearch,
                                   options: []) != nil
            guard let value = (exact ? hit(phrase) : nil) ?? hit(first) else { return }
            coverage[index, default: []].formUnion(matched)
            candidates.append(Candidate(hit: value, meeting: index, kind: kind, position: position,
                                        matched: matched, exact: exact, start: start))
        }

        for (index, meeting) in all.enumerated() {
            let short = SessionLookup.shortID(meeting.id)
            let sample: Bool? = meeting.isSample ? true : nil
            consider(meeting.title, meeting: index, kind: 0, position: 0) { _ in
                .init(meeting_id: short, meeting_title: meeting.title, match_kind: "title",
                      snippet: meeting.title, timestamp: nil, sample: sample)
            }
            if let summary = SessionLookup.summaryMarkdown(for: meeting, root: root) {
                consider(summary, meeting: index, kind: 1, position: 0) { needle in
                    snippet(in: summary, around: needle).map {
                        .init(meeting_id: short, meeting_title: meeting.title, match_kind: "summary",
                              snippet: $0, timestamp: nil, sample: sample)
                    }
                }
            }
            if let data = SessionLookup.transcriptData(for: meeting, root: root),
               prefilter?.mayMatch(transcriptJSON: data) != false,
               let transcript = SessionLookup.transcript(from: data) {
                for (position, segment) in transcript.segments.enumerated() {
                    consider(segment.text, meeting: index, kind: 2, position: position, start: segment.start) { _ in
                        .init(meeting_id: short, meeting_title: meeting.title, match_kind: "transcript",
                              snippet: segment.text, timestamp: nil, sample: sample)
                    }
                }
            }
        }

        var meetingsWithTerm: [String: Int] = [:]
        for words in coverage.values { for word in words { meetingsWithTerm[word, default: 0] += 1 } }
        let total = Double(max(1, all.count))
        func weight(_ words: [String]) -> Double {
            var sum = 0.0
            for word in words {
                let meetingsWithWord = Double(max(1, meetingsWithTerm[word] ?? 1))
                sum += log(1 + total / meetingsWithWord)
            }
            return sum
        }
        var meetingWeights: [Int: Double] = [:]
        for (meeting, words) in coverage { meetingWeights[meeting] = weight(Array(words)) }

        let complete = requireAllWords ? Set(coverage.filter { $0.value.count == terms.count }.keys) : []
        var kept: [Candidate] = []
        var order: [(exact: Bool, meetingWeight: Double, score: Double, meeting: Int, kind: Int, position: Int,
                     index: Int)] = []
        for candidate in candidates where complete.isEmpty || complete.contains(candidate.meeting) {
            order.append((candidate.exact, meetingWeights[candidate.meeting] ?? 0, weight(candidate.matched),
                          candidate.meeting, candidate.kind, candidate.position, kept.count))
            kept.append(candidate)
        }
        order.sort { lhs, rhs in
            if lhs.exact != rhs.exact { return lhs.exact }
            if lhs.meetingWeight != rhs.meetingWeight { return lhs.meetingWeight > rhs.meetingWeight }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.meeting != rhs.meeting { return lhs.meeting < rhs.meeting }
            if lhs.kind != rhs.kind { return lhs.kind < rhs.kind }
            return lhs.position < rhs.position
        }

        var transcriptHits: [Int: Int] = [:]
        var hits: [SessionFormatter.SearchHit] = []
        for key in order where hits.count < limit {
            let candidate = kept[key.index]
            if candidate.kind == 2, let transcriptHitsPerMeeting {
                let count = transcriptHits[candidate.meeting, default: 0]
                guard count < transcriptHitsPerMeeting else { continue }
                transcriptHits[candidate.meeting] = count + 1
            }
            var hit = candidate.hit
            if let start = candidate.start { hit.timestamp = Transcript.stamp(start) }
            hits.append(hit)
        }
        return hits
    }

    static func folded(_ text: String) -> String {
        let folding = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        if hasOnlySingleSpaces(folding) { return folding }
        return folding.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func hasOnlySingleSpaces(_ text: String) -> Bool {
        var previous: Unicode.Scalar?
        for scalar in text.unicodeScalars {
            if scalar == " " {
                guard let before = previous, before != " " else { return false }
            } else if scalar.isASCII ? (0x09...0x0D).contains(scalar.value) : scalar.properties.isWhitespace {
                return false
            } else if previous == " ", !scalar.isASCII {
                return false
            }
            previous = scalar
        }
        return previous != " "
    }

    static func searchTerms(_ foldedQuery: String) -> [String] {
        var seen = Set<String>()
        let words = foldedQuery.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        let meaningful = words.filter { $0.count > 1 || $0.unicodeScalars.contains { !$0.isASCII } }
        return meaningful.isEmpty ? words : meaningful
    }

    static func wordRange(of needle: String, in text: String,
                          options: String.CompareOptions = []) -> Range<String.Index>? {
        wordRange(of: needle, in: text, byteSearch: options.isEmpty && byteSearchApplies(to: text), options: options)
    }

    private static func wordRange(of needle: String, in text: String, byteSearch: Bool,
                                  options: String.CompareOptions) -> Range<String.Index>? {
        let wholeWord = needle.count <= 3 && needle.unicodeScalars.allSatisfy(\.isASCII)
        var start = text.startIndex
        while start < text.endIndex,
              let range = occurrence(of: needle, in: text, from: start, byteSearch: byteSearch, options: options) {
            guard wholeWord else { return range }
            let before = range.lowerBound > text.startIndex ? text[text.index(before: range.lowerBound)] : nil
            let after = range.upperBound < text.endIndex ? text[range.upperBound] : nil
            if !isWordCharacter(before) && !isWordCharacter(after) { return range }
            start = text.index(after: range.lowerBound)
        }
        return nil
    }

    private static func occurrence(of needle: String, in text: String, from start: String.Index, byteSearch: Bool,
                                   options: String.CompareOptions) -> Range<String.Index>? {
        guard options.isEmpty, !needle.isEmpty, byteSearch, byteSearchApplies(to: needle) else {
            return text.range(of: needle, options: options, range: start..<text.endIndex)
        }
        var haystack = text
        var pattern = needle
        return haystack.withUTF8 { bytes -> Range<String.Index>? in
            pattern.withUTF8 { part in
                guard let base = bytes.baseAddress else { return nil }
                let from = text.utf8.distance(from: text.utf8.startIndex, to: start)
                guard let found = memmem(base + from, bytes.count - from, part.baseAddress, part.count) else {
                    return nil
                }
                let first = text.utf8.index(text.utf8.startIndex, offsetBy: UnsafeRawPointer(base).distance(to: found))
                return first..<text.utf8.index(first, offsetBy: part.count)
            }
        }
    }

    private static func byteSearchApplies(to text: String) -> Bool {
        text.utf8.allSatisfy { $0 < 0x80 && $0 != 0x0D }
    }

    private static func isWordCharacter(_ character: Character?) -> Bool {
        guard let character else { return false }
        return character.isLetter || character.isNumber
    }

    static func snippet(in haystack: String, around needle: String) -> String? {
        guard let range = wordRange(of: needle, in: haystack, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return nil
        }
        let start = haystack.index(
            range.lowerBound,
            offsetBy: -40,
            limitedBy: haystack.startIndex) ?? haystack.startIndex
        let end = haystack.index(
            range.upperBound,
            offsetBy: 40,
            limitedBy: haystack.endIndex) ?? haystack.endIndex
        var snippet = String(haystack[start..<end])
        if start != haystack.startIndex { snippet = "…" + snippet }
        if end != haystack.endIndex { snippet += "…" }
        return snippet
    }
}
