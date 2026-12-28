// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import NoodleRuntime
import WinUI

/// A bot's spending budget in Edit Bot, for this PC's bots: tokens per period, saved with the bot, then what the saved one
/// counts now and Reset Budget, which takes effect at once, as on the Mac.
@MainActor final class BudgetSection {
    let root: StackPanel
    private let runtime: LocalRuntime
    private let bot: Foundation.UUID
    private let tokens: TextBox, length: TextBox, unit: ComboBox
    /// After a change, so the editor can check what was typed.
    var changed: (() -> Void)?

    init(runtime: LocalRuntime, bot: Foundation.UUID, name: String) {
        self.runtime = runtime
        self.bot = bot
        root = Xaml.load("""
        <StackPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Spacing="8">
          <Grid ColumnSpacing="8">
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="72"/><ColumnDefinition Width="120"/></Grid.ColumnDefinitions>
            <TextBox x:Name="Tokens" Header="Spending budget (tokens)" PlaceholderText="No limit" InputScope="Number"/>
            <TextBlock Grid.Column="1" Text="per" VerticalAlignment="Bottom" Margin="0,0,0,7"/>
            <TextBox x:Name="Length" Grid.Column="2" VerticalAlignment="Bottom" InputScope="Number" AutomationProperties.Name="Period length"/>
            <ComboBox x:Name="Unit" Grid.Column="3" VerticalAlignment="Bottom" HorizontalAlignment="Stretch" AutomationProperties.Name="Period"/>
          </Grid>
          <TextBlock TextWrapping="Wrap" Style="{StaticResource CaptionTextBlockStyle}" Foreground="{ThemeResource TextFillColorSecondaryBrush}"
                     Text="\(MessageText.escaped("Once \(name) uses this many tokens in the period, it finishes its turn and stops. Messages wait for it until its oldest tokens leave the period or you reset the budget."))"/>
          <Grid x:Name="Used" ColumnSpacing="12" Visibility="Collapsed">
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <TextBlock x:Name="UsedText" TextWrapping="Wrap" VerticalAlignment="Center"/>
            <Button x:Name="Reset" Grid.Column="1" Content="Reset Budget"/>
          </Grid>
        </StackPanel>
        """) as! StackPanel
        tokens = Xaml.find(root, "Tokens")
        length = Xaml.find(root, "Length")
        unit = Xaml.find(root, "Unit")
        let saved = runtime.budgets.budgets[bot]?.limit
        tokens.text = saved.map { String($0.tokens) } ?? ""
        length.text = String(saved?.length ?? 1)
        for choice in TokenLimit.Unit.allCases { unit.items.append(choice.name(count: 2)) }
        unit.selectedIndex = Int32(TokenLimit.Unit.allCases.firstIndex(of: saved?.unit ?? .weeks) ?? 0)
        for box in [tokens, length] { box.textChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.changed?() } } }
        (Xaml.find(root, "Reset") as Button).click.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                try? self.runtime.resetBudget(for: self.bot)
                self.showUsed()
            }
        }
        showUsed()
    }

    private func showUsed() {
        guard let budget = runtime.budgets.budgets[bot] else { return }
        let used = runtime.budgets.used(by: bot) ?? 0, until = runtime.budgets.holds[bot]
        (Xaml.find(root, "Used") as Grid).visibility = .visible
        (Xaml.find(root, "UsedText") as TextBlock).text = until.map(BotBudgets.status(until:))
            ?? "Used \(used.formatted()) of \(budget.limit.tokens.formatted()) tokens"
        (Xaml.find(root, "Reset") as Button).isEnabled = used > 0
    }

    /// What was typed: a number of tokens over a period, or none for no limit. Nil when it is neither.
    static func limit(tokens: String, length: String, unit: TokenLimit.Unit) -> TokenLimit?? {
        func number(_ text: String) -> Int? {
            text.allSatisfy { $0.isASCII && $0.isNumber } ? Int(text) : nil
        }
        // A large number is often written in groups; the period's length is whole, so "1.5" is not one.
        let tokens = tokens.filter { !$0.isWhitespace && !",.'’".contains($0) }, length = length.trimmingCharacters(in: .whitespaces)
        if tokens.isEmpty { return .some(nil) }
        guard let count = number(tokens), count > 0, let length = number(length), length > 0, length <= 1000 else { return nil }
        return TokenLimit(tokens: count, length: length, unit: unit)
    }

    private var typed: TokenLimit?? {
        let units = TokenLimit.Unit.allCases
        return Self.limit(tokens: tokens.text, length: length.text, unit: units.indices.contains(Int(unit.selectedIndex)) ? units[Int(unit.selectedIndex)] : .weeks)
    }

    var isValid: Bool { typed != nil }

    func save() throws {
        guard let typed, typed != runtime.budgets.budgets[bot]?.limit else { return }
        try runtime.setBudget(typed, for: bot)
    }
}
