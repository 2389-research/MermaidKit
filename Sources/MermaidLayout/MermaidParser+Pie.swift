import Foundation

extension MermaidParser {

    /// Parses a `pie` chart: an optional `title` (on the header line or the
    /// next), then `"Label" : 42.5` slice rows. Nil when no valid slice parses.
    ///
    /// A negative value is mermaid's own rejection ("Negative values are not
    /// allowed in pie charts"); this draws the slices it can and hands the
    /// dropped row's index to `setAside`, so nothing disappears silently.
    static func parsePie(header: String, body: [String],
                         setAside: (Int, String) -> Void = { _, _ in }) -> PieChart? {
        #if DEBUG
        chartParseHook?()
        #endif
        var title: String?
        var first = 0

        // Title can ride the header line or the next line.
        if let range = header.range(of: "title ") {
            title = String(header[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        } else if let line = body.first, line.hasPrefix("title ") {
            title = String(line.dropFirst("title ".count)).trimmingCharacters(in: .whitespaces)
            first = 1
        }

        var slices: [PieChart.Slice] = []
        for index in first..<body.count {
            let line = body[index]
            // "Label" : 42.5
            guard let colon = line.lastIndex(of: ":") else { continue }
            let rawLabel = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let label = rawLabel.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            let valueText = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            guard !label.isEmpty, let value = MermaidParser.finiteDouble(valueText) else { continue }
            guard value >= 0 else {
                setAside(index, "the slice value \(valueText) is negative, which mermaid rejects; the chart draws the rest without it")
                continue
            }
            slices.append(PieChart.Slice(label: label, value: value))
        }
        guard !slices.isEmpty else { return nil }
        return PieChart(title: title, slices: slices)
    }
}
