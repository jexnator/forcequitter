public extension [String] {
    /// The way one would say it: "A", "A and B", "A, B and C".
    var spoken: String {
        count < 2 ? first ?? "" : dropLast().joined(separator: ", ") + " and " + self[count - 1]
    }
}
