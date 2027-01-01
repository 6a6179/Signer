import Foundation

/// The page Safari gets when iOS does not react to the install link itself. It goes to the link on its own and keeps a
/// button for when that is ignored.
enum InstallPage {
    static func html(for link: InstallLink) -> Data {
        let name = escaped(link.item.name)
        let address = escaped(link.installURL.absoluteString)
        return Data("""
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Install \(name)</title>
        <style>
        :root { color-scheme: light dark; }
        body { font: -apple-system-body; margin: 0; min-height: 100vh; display: grid; place-content: center;
               text-align: center; padding: 24px; box-sizing: border-box; }
        h1 { font: -apple-system-title1; font-weight: 700; margin: 0 0 8px; }
        p { margin: 0 0 24px; opacity: .7; }
        a { display: inline-block; background: #0a84ff; color: #fff; text-decoration: none; font-weight: 600;
            padding: 14px 32px; border-radius: 999px; }
        </style>
        </head>
        <body>
        <main>
        <h1>\(name)</h1>
        <p>Tap Install, then go back to Signer.</p>
        <a id="install" href="\(address)">Install</a>
        </main>
        <script>location.href = document.getElementById("install").href</script>
        </body>
        </html>
        """.utf8)
    }

    private static func escaped(_ text: String) -> String {
        text.replacing("&", with: "&amp;")
            .replacing("<", with: "&lt;")
            .replacing(">", with: "&gt;")
            .replacing("\"", with: "&quot;")
            .replacing("'", with: "&#39;")
    }
}
