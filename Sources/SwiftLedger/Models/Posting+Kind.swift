// MARK: - Delimiters

import Foundation

public extension Posting.Kind {
    /// `name` written the way a journal writes it for this kind.
    func delimited(_ name: String) -> String {
        switch self {
        case .real: name
        case .virtual: "(\(name))"
        case .balancedVirtual: "[\(name)]"
        }
    }
}

extension Posting.Kind {
    /// The bare name and the kind a written account token states: `(name)` is
    /// virtual, `[name]` balanced virtual, anything else real and taken
    /// verbatim.
    ///
    /// Both ends must match and there must be something between them, so an
    /// unmatched bracket (`[Reserve:capital`) is part of the name, as are
    /// parentheses in the middle of one (`Assets:Car (old)`) and an empty pair
    /// (`()`), which `Transaction` refuses as a name with an empty part.
    /// Only the outermost pair is stripped here, `((A))` giving `(A)`, and
    /// the parser then books the name under the one inside every pair, `A`,
    /// as hledger 2.0 books it (`AccountNameRewrites.booked(_:)`). Space just
    /// inside the delimiters is part of the name, as hledger 2.0 reads it, so
    /// `( Reserve:capital )` is another account than `(Reserve:capital)`, and
    /// is written back with its spaces.
    ///
    /// The parser reads every posting line through this, on the token past the
    /// status marker and the two-space gap. `Transaction` refuses a posting
    /// whose name is itself a matched pair, because a real one is written bare
    /// and would come back from the next parse virtual, and a virtual one
    /// would come back under the name inside the pair.
    static func split(_ token: String) -> (name: String, kind: Posting.Kind) {
        guard token.count >= 3,
              let open = token.first, let close = token.last,
              let kind = Posting.Kind(open: open, close: close) else { return (token, .real) }
        let inner = String(token.dropFirst().dropLast())
        guard !inner.isEmpty else { return (token, .real) }
        return (inner, kind)
    }

    /// The kind a pair of delimiters states, or `nil` when they are not a
    /// matched virtual-posting pair.
    init?(open: Character, close: Character) {
        switch (open, close) {
        case ("(", ")"): self = .virtual
        case ("[", "]"): self = .balancedVirtual
        default: return nil
        }
    }
}
