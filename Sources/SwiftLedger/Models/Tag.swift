import Foundation

/// A `name:value` tag in a comment, as hledger reads one.
///
/// A tag is a name and a colon, the name being the last word before the
/// colon, and its value runs to the next comma or the end of the line, spaces
/// at either end taken off. So `; trip:paris, kind: food` holds two tags,
/// while in `; other:1 date:2024` the second colon is part of `other`'s value.
/// `Posting.writtenDates` walks a comment the same way for the two tags that
/// date a posting.
struct Tag: Hashable {
    var name: String
    var value: String

    /// Every tag in `text`, in the order written. Each line of a multi-line
    /// comment is read on its own, and the `;` opening a comment line is no
    /// part of the first tag's name, `;type: L` naming `type`.
    static func all(in text: some StringProtocol) -> [Tag] {
        text.split(whereSeparator: \.isNewline).flatMap { line -> [Tag] in
            var tags: [Tag] = []
            var rest = line.drop { $0 == " " || $0 == "\t" }
            if rest.first == ";" { rest = rest.dropFirst() }
            while let colon = rest.firstIndex(of: ":") {
                let name = rest[..<colon].split(omittingEmptySubsequences: false, whereSeparator: \.isWhitespace).last
                rest = rest[rest.index(after: colon)...]
                // A colon with no name before it is text, and the next tag
                // may start straight after it.
                guard let name, !name.isEmpty else { continue }
                let end = rest.firstIndex(of: ",") ?? rest.endIndex
                tags.append(Tag(name: String(name), value: rest[..<end].trimmingCharacters(in: .whitespaces)))
                rest = rest[end...].dropFirst()
            }
            return tags
        }
    }
}
