import CVScoutCore
import SwiftUI

/// The accounts that agents made on job sites, and whether they may.
struct AccountsPage: View {
    private struct Everything: Sendable, Equatable {
        let isAllowed: Bool
        let accounts: [SiteAccount]
        let waiting: [Draft]
    }

    let store: Store
    @State private var live = Live<Everything>()
    @State private var work = Action()
    @State private var selection: SiteAccount.ID?
    @State private var copied: SiteAccount.ID?
    @State private var forgetting: SiteAccount?
    @State private var width: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let problem = work.problem ?? live.problem { ProblemText(text: problem).padding(16) }
            if let all = live.value {
                rules(all).padding(20)
                Divider()
                if all.accounts.isEmpty {
                    Nothing("No Accounts", "key", "When an agent makes an account to send an application, it shows up here with its password.")
                } else {
                    table(all.accounts)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onSettledChange(of: { $0.size.width }) { width = $0 }
        .navigationSubtitle(live.value.map { count($0.accounts.count, "account") } ?? "")
        .task {
            await live.follow(store) { db in
                Everything(isAllowed: try store.agentsMayUseAccounts(db), accounts: try store.siteAccounts(db), waiting: try store.draftsForAccounts(db))
            }
        }
        .task(id: copied) {
            guard copied != nil, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            copied = nil
        }
        .confirmationDialog(
            "Forget this account?", isPresented: Binding { forgetting != nil } set: { if !$0 { forgetting = nil } }, presenting: forgetting
        ) { account in
            Button("Forget Account", role: .destructive) { act { try $0.forgetAccount(account.id) } }
        } message: { account in
            Text(
                "CV Scout deletes its password, so copy that first if you want to keep it. \(account.site) still has the account, so an agent can’t sign up there with the same address again."
            )
        }
    }

    private func rules(_ all: Everything) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Let agents make and use accounts on job sites", isOn: Binding { all.isAllowed } set: { allowed in act { try $0.letAgentsUseAccounts(allowed) } })
                .toggleStyle(.switch).disabled(work.isBusy)
            Text(
                """
                Agents then sign up with your email address and accept the site’s account terms for you, but only to send an application you \
                approved. They never use accounts from Google, LinkedIn and the like. The browser fills in the passwords, so \
                agents don’t see them. They are in a file on this Mac that only your user account can read.
                """
            ).note()
            Banner("Treat every account that CV Scout uses as a throwaway. Don’t keep anything important in one, don’t use its password anywhere else, and never put an account of your own in its place.")
            if !all.waiting.isEmpty {
                HStack(spacing: 12) {
                    Text(
                        "\(count(all.waiting.count, "application")) \(all.waiting.count == 1 ? "was" : "were") left to you because of an account. To try one first, open it under Applications."
                    ).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(all.waiting.count == 1 ? "Let Agents Send It" : "Let Agents Send All \(all.waiting.count.formatted())") {
                        let shown = all.waiting.map(Store.Shown.init)
                        act { try $0.letAgentsSignIn(shown) }
                    }
                    .disabled(work.isBusy).help("You still have to approve them")
                }
                .padding(10).inset()
            }
        }
    }

    private func table(_ accounts: [SiteAccount]) -> some View {
        Table(accounts, selection: $selection) {
            TableColumn("Site") { account in
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.site).fontWeight(.medium).lineLimit(1).help(account.site)
                    Text("Made for \(account.company)").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(.vertical, 3)
            }
            .width(min: 180, ideal: max(200, (width - 420) / 3))
            if width > 860 { TableColumn("Signs In As") { Text($0.username ?? $0.email).lineLimit(1).help($0.username ?? $0.email) }.width(min: 140, ideal: max(160, (width - 420) / 3)) }
            TableColumn("State") { account in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        if account.state == .locked { Circle().fill(RowColor(.orange)).frame(width: 7, height: 7).accessibilityHidden(true) }
                        Text(account.state.name).lineLimit(1)
                    }
                    if let note = account.note { Text(note).font(.subheadline).foregroundStyle(.secondary).lineLimit(2).help(note) }
                }
            }
            .width(min: 160, ideal: max(180, (width - 420) / 3))
            TableColumn("Last Used") { Text(ago($0.usedAt)).lineLimit(1) }.width(min: 80, ideal: 100, max: 140)
            TableColumn("") { account in
                HStack(spacing: 14) {
                    Button(copied == account.id ? "Copied" : "Copy Password") { copy(account) }.inRow().disabled(work.isBusy)
                    more(account)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(136)
        }
        .contextMenu(forSelectionType: SiteAccount.ID.self) { ids in
            if let account = accounts.first(where: { ids.contains($0.id) }) { menu(account) }
        }
        .anewForColumns(from: [860], at: width)
    }

    /// The same menu as a right click on the row.
    private func more(_ account: SiteAccount) -> some View {
        Menu { menu(account) } label: { Image(systemName: "ellipsis").frame(width: 22, height: 22).contentShape(Rectangle()) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().disabled(work.isBusy)
            .help("More").accessibilityLabel("More for \(account.site)")
    }

    @ViewBuilder private func menu(_ account: SiteAccount) -> some View {
        if account.state == .locked {
            Button("It Works Again") { act { try $0.unlockAccount(account.id) } }
            Divider()
        }
        Button("Open Site") { if let url = webLink("https://\(account.site)") { NSWorkspace.shared.open(url) } }
        if let name = account.username { Button("Copy User Name") { copy(name) } }
        Button("Copy Email") { copy(account.email) }
        Button("Copy Password") { copy(account) }
        Divider()
        Button("Forget…", role: .destructive) { forgetting = account }
    }

    private func copy(_ text: String, isSecret: Bool = false) {
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        clipboard.setString(text, forType: .string)
        // Clipboard managers that keep to nspasteboard.org don't store it then.
        if isSecret { clipboard.setString("", forType: .init("org.nspasteboard.ConcealedType")) }
    }

    private func copy(_ account: SiteAccount) {
        Task {
            guard let password = await work.run({ [store] in try store.password(ofAccount: account.id) }) else { return }
            copy(password, isSecret: true)
            copied = account.id
        }
    }

    private func act(_ change: @escaping @Sendable (Store) throws -> Void) {
        Task { _ = await work.run { [store] in try change(store) } }
    }
}
