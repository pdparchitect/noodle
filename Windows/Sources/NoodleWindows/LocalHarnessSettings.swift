import WinUI

/// Harnesses on This PC: signing in to each in PowerShell, and retrying the bots that waited for it. From Settings, and
/// from Sign in… where a conversation says its bots wait for a sign-in.
@MainActor enum LocalHarnessSettings {
    /// Set while it is open, so asking again, as from both places, opens it once.
    private static var isOpen = false

    static func show(for runtime: LocalRuntime, over root: UIElement) async {
        guard !isOpen else { return }
        isOpen = true
        defer { isOpen = false }
        let dialog = Dialog.load("""
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
                       Title="Harnesses on This PC" CloseButtonText="Done">
          <StackPanel x:Name="Harnesses" Spacing="12"/>
        </ContentDialog>
        """, over: root)
        let content: StackPanel = Xaml.find(dialog, "Harnesses")
        let message = TextBlock()
        message.textWrapping = .wrap
        let providers = runtime.installedHarnesses
        message.text = providers.isEmpty
            ? "Install Claude Code or Codex, then reopen Noodle."
            : "Sign in to a harness in PowerShell, then retry any bots waiting for that sign-in."
        content.children.append(message)
        for provider in providers {
            let button = Button()
            button.content = "Sign in to \(provider.displayName)…"
            button.click.addHandler { _, _ in
                MainActor.assumeIsolated {
                    do { try runtime.signIn(provider) }
                    catch { message.text = error.localizedDescription }
                }
            }
            content.children.append(button)
        }
        if !providers.isEmpty {
            let retry = Button()
            retry.content = "Retry Bots"
            retry.click.addHandler { _, _ in
                MainActor.assumeIsolated {
                    do {
                        try runtime.retryAfterSignIn()
                        message.text = "Retried bots waiting for sign-in."
                    } catch { message.text = error.localizedDescription }
                }
            }
            content.children.append(retry)
        }
        _ = await Dialog.show(dialog)
    }
}
