import Foundation

/// Which files are Markdown, for every platform; reading one as a document needs Apple's Foundation.
public enum MarkdownFile {
    /// Told apart by name or media type, as files arrive with all sorts of both.
    public static func isMarkdown(name: String, mediaType: String) -> Bool {
        ["md", "markdown", "mdown", "mkd", "mkdn"].contains((name as NSString).pathExtension.lowercased()) ||
            ["text/markdown", "text/x-markdown"].contains(mediaType.lowercased())
    }
}
