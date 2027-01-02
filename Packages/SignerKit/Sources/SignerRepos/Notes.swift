public extension String {
    /// For what a repo says about an app or a version. That is often Markdown, or made by a machine. Without the signs for
    /// headings and the like, and with commits as short as everybody writes them, people can read it.
    ///
    /// Anybody can write such a text. None of these look past the end of a line, because with thousands of empty ones, they
    /// would go through all of them again from every single one.
    var withoutMarkup: String {
        replacing(/(?m)^#{1,6}[ \t]+/, with: "").replacing("**", with: "").replacing("`", with: "")
            .replacing(/(?m)^([ \t]*)[-*][ \t]+/) { "\($0.1)• " }
            .replacing(/\b([0-9a-f]{7})[0-9a-f]{33}\b/) { String($0.1) }
    }

    /// The same without empty lines, for where there is only space for a few.
    var withoutEmptyLines: String { replacing(/\n\s*\n/, with: "\n") }
}
