import Foundation
import SwiftUI
#if canImport(Darwin)
import Darwin
#endif

/// Saved LDN / LAN peer group (e.g. Tailscale friends, ZeroTier squad, or home Wi-Fi peers).
struct SavedLDNGroup: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var peers: String
}

/// Public room entry parsed from a configurable community LDN / RyuLDN JSON endpoint.
struct LDNLobbyRoom: Identifiable, Equatable {
    let id: String
    let name: String
    let gameName: String
    let titleId: String
    let hostIP: String
    let players: Int
    let maxPlayers: Int
}

enum LDNStore {
    private static let groupsKey = "ibuilder.ldn.saved_groups.v1"
    private static let feedURLKey = "ibuilder.ldn.lobby_feed_url.v1"

    static func loadGroups() -> [SavedLDNGroup] {
        guard let data = UserDefaults.standard.data(forKey: groupsKey),
              let decoded = try? JSONDecoder().decode([SavedLDNGroup].self, from: data) else {
            return []
        }
        return decoded
    }

    static func saveGroups(_ groups: [SavedLDNGroup]) {
        if let data = try? JSONEncoder().encode(groups) {
            UserDefaults.standard.set(data, forKey: groupsKey)
        }
    }

    static var feedURL: String {
        get { UserDefaults.standard.string(forKey: feedURLKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: feedURLKey) }
    }

    /// Resolves a hostname (e.g. Tailscale MagicDNS or community LDN host) to its first IPv4 address.
    static func resolveIPv4(_ host: String) -> String? {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let normalized = LanPeersLogic.normalize(trimmed) { return normalized }

        var hints = addrinfo(
            ai_flags: 0,
            ai_family: AF_INET,
            ai_socktype: SOCK_STREAM,
            ai_protocol: 0,
            ai_addrlen: 0,
            ai_canonname: nil,
            ai_addr: nil,
            ai_next: nil
        )
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(trimmed, nil, &hints, &res) == 0, let first = res else { return nil }
        defer { freeaddrinfo(res) }

        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        var addr = first.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
        guard inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
        return String(cString: buf)
    }

    /// Parses common community LDN/RyuLDN JSON room lists (`[{...}]` or `{"rooms":[...]}`).
    static func parseLobbyJSON(_ data: Data) -> [LDNLobbyRoom] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let rawList: [[String: Any]]
        if let arr = obj as? [[String: Any]] {
            rawList = arr
        } else if let dict = obj as? [String: Any], let arr = (dict["rooms"] ?? dict["lobbies"] ?? dict["data"]) as? [[String: Any]] {
            rawList = arr
        } else {
            return []
        }

        return rawList.enumerated().compactMap { idx, item in
            let ip = (item["ip"] ?? item["host"] ?? item["address"] ?? item["peer"]) as? String ?? ""
            guard !ip.isEmpty else { return nil }
            let name = (item["name"] ?? item["room_name"] ?? item["host_name"]) as? String ?? "LDN Room #\(idx + 1)"
            let game = (item["game_name"] ?? item["game"] ?? item["title"]) as? String ?? ""
            let tid = (item["title_id"] ?? item["content_id"] ?? item["tid"]) as? String ?? ""
            let players = (item["player_count"] ?? item["players"] ?? item["node_count"]) as? Int ?? 1
            let maxPlayers = (item["max_player_count"] ?? item["max_players"] ?? item["node_count_max"]) as? Int ?? 8
            return LDNLobbyRoom(
                id: "\(idx)-\(ip)-\(tid)",
                name: name,
                gameName: game,
                titleId: tid.uppercased(),
                hostIP: ip,
                players: players,
                maxPlayers: maxPlayers
            )
        }
    }
}

/// Sheet for managing saved LDN/Tailscale/ZeroTier peer groups, resolving hostnames to IPv4,
/// and browsing a configurable community LDN/RyuLDN lobby JSON feed.
struct LDNLobbySheet: View {
    let titleId: String
    let onApplyPeers: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var groups: [SavedLDNGroup] = []
    @State private var newGroupName = ""
    @State private var newGroupPeers = ""
    @State private var groupError: String?

    @State private var hostInput = ""
    @State private var resolving = false
    @State private var resolvedFeedback: (text: String, ok: Bool)?

    @State private var feedURL = ""
    @State private var loadingFeed = false
    @State private var rooms: [LDNLobbyRoom] = []
    @State private var feedError: String?
    @State private var filterCurrentGame = true

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    savedGroupsCard
                    dnsResolveCard
                    communityFeedCard
                }
                .padding(Theme.inset)
            }
            .background(Theme.ground.ignoresSafeArea())
            .navigationTitle("LDN & Lobbies")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fermer") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            groups = LDNStore.loadGroups()
            feedURL = LDNStore.feedURL
        }
    }

    private var savedGroupsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Groupes de pairs enregistrés", caption: "Tailscale, ZeroTier ou Wi-Fi local — 1 clic pour appliquer.")
            if groups.isEmpty {
                Text("Aucun groupe enregistré. Ajoute tes amis Tailscale/ZeroTier ou pairs LAN ci-dessous.")
                    .font(Theme.body(12)).foregroundStyle(Theme.muted)
            } else {
                ForEach(groups) { g in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(g.name).font(Theme.body(14, .semibold)).foregroundStyle(Theme.text)
                            Text(g.peers).font(Theme.body(11)).foregroundStyle(Theme.muted).lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        Button("Appliquer") {
                            applyPeers(g.peers)
                        }
                        .font(Theme.body(12, .semibold))
                        .foregroundStyle(Theme.ok)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Capsule().fill(Theme.ok.opacity(0.14)))
                        .buttonStyle(.plain)

                        Button {
                            groups.removeAll { $0.id == g.id }
                            LDNStore.saveGroups(groups)
                        } label: {
                            Image(systemName: "trash").font(.system(size: 13)).foregroundStyle(Theme.dim)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.ground))
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                TextField("Nom (ex. Amis Tailscale)", text: $newGroupName)
                    .font(Theme.body(13)).foregroundStyle(Theme.text)
                    .padding(.horizontal, 10).frame(height: 36)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.ground))
                TextField("IPv4 séparées par virgules (ex. 100.64.0.12, 100.64.0.15)", text: $newGroupPeers)
                    .font(Theme.body(13)).foregroundStyle(Theme.text)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .padding(.horizontal, 10).frame(height: 36)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.ground))
                if let groupError {
                    Text(groupError).font(Theme.body(11)).foregroundStyle(Theme.warn)
                }
                Button {
                    let name = newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else { groupError = "Donne un nom au groupe."; return }
                    guard let norm = LanPeersLogic.normalize(newGroupPeers) else {
                        groupError = "Adresse IPv4 invalide."; return
                    }
                    groupError = nil
                    groups.append(SavedLDNGroup(name: name, peers: norm))
                    LDNStore.saveGroups(groups)
                    newGroupName = ""
                    newGroupPeers = ""
                } label: {
                    Text("Enregistrer le groupe")
                        .font(Theme.body(13, .semibold))
                        .foregroundStyle(Theme.text)
                        .frame(maxWidth: .infinity).frame(height: 36)
                        .background(Capsule().fill(Theme.raised))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.surface))
    }

    private var dnsResolveCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Résoudre un nom d'hôte (DNS → IPv4)", caption: "Pratique pour MagicDNS Tailscale ou un serveur communautaire.")
            HStack(spacing: 8) {
                TextField("ex. ami.tail12345.ts.net", text: $hostInput)
                    .font(Theme.body(13)).foregroundStyle(Theme.text)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .padding(.horizontal, 10).frame(height: 36)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.ground))
                Button {
                    resolving = true
                    resolvedFeedback = nil
                    let query = hostInput
                    Task.detached(priority: .userInitiated) {
                        let ip = LDNStore.resolveIPv4(query)
                        await MainActor.run {
                            resolving = false
                            if let ip {
                                resolvedFeedback = ("Résolu : \(ip) — ajouté aux pairs.", true)
                                applyPeers(ip, append: true)
                            } else {
                                resolvedFeedback = ("Impossible de résoudre cet hôte en IPv4.", false)
                            }
                        }
                    }
                } label: {
                    if resolving {
                        ProgressView().frame(width: 68, height: 36)
                    } else {
                        Text("Ajouter")
                            .font(Theme.body(13, .semibold))
                            .foregroundStyle(Theme.ok)
                            .frame(width: 68, height: 36)
                            .background(Capsule().fill(Theme.ok.opacity(0.14)))
                    }
                }
                .buttonStyle(.plain)
                .disabled(resolving || hostInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let resolvedFeedback {
                Text(resolvedFeedback.text)
                    .font(Theme.body(11))
                    .foregroundStyle(resolvedFeedback.ok ? Theme.ok : Theme.warn)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.surface))
    }

    private var communityFeedCard: some View {
        let shownRooms = filterCurrentGame
            ? rooms.filter { $0.titleId.isEmpty || $0.titleId == titleId.uppercased() }
            : rooms
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Annuaire de lobbies LDN (JSON)", caption: "Colle l'URL HTTPS d'un annuaire communautaire RyuLDN/LAN.")
            HStack(spacing: 8) {
                TextField("https://.../rooms.json", text: $feedURL)
                    .font(Theme.body(13)).foregroundStyle(Theme.text)
                    .keyboardType(.URL)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .padding(.horizontal, 10).frame(height: 36)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.ground))
                Button {
                    fetchFeed()
                } label: {
                    if loadingFeed {
                        ProgressView().frame(width: 78, height: 36)
                    } else {
                        Text("Actualiser")
                            .font(Theme.body(12, .semibold))
                            .foregroundStyle(Theme.text)
                            .frame(width: 78, height: 36)
                            .background(Capsule().fill(Theme.raised))
                    }
                }
                .buttonStyle(.plain)
                .disabled(loadingFeed || feedURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Toggle("Filtrer sur ce jeu (\(titleId.uppercased()))", isOn: $filterCurrentGame)
                .font(Theme.body(12)).foregroundStyle(Theme.muted)
            if let feedError {
                Text(feedError).font(Theme.body(11)).foregroundStyle(Theme.warn)
            }
            if !shownRooms.isEmpty {
                ForEach(shownRooms) { room in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(room.name).font(Theme.body(13, .semibold)).foregroundStyle(Theme.text)
                            Text("\(room.gameName.isEmpty ? room.titleId : room.gameName) • \(room.players)/\(room.maxPlayers) • \(room.hostIP)")
                                .font(Theme.body(11)).foregroundStyle(Theme.muted).lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        Button("Rejoindre") {
                            connectRoom(room)
                        }
                        .font(Theme.body(12, .semibold))
                        .foregroundStyle(Theme.ok)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Capsule().fill(Theme.ok.opacity(0.14)))
                        .buttonStyle(.plain)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.ground))
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.surface))
    }

    private func fetchFeed() {
        let trimmed = feedURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme?.lowercased() == "https" else {
            feedError = "URL HTTPS invalide."
            return
        }
        LDNStore.feedURL = trimmed
        loadingFeed = true
        feedError = nil
        Task {
            do {
                let (data, resp) = try await URLSession.shared.data(from: url)
                if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    await MainActor.run {
                        loadingFeed = false
                        feedError = "HTTP \(http.statusCode)"
                    }
                    return
                }
                let parsed = LDNStore.parseLobbyJSON(data)
                await MainActor.run {
                    loadingFeed = false
                    rooms = parsed
                    if parsed.isEmpty { feedError = "Aucun salon trouvé dans cette réponse JSON." }
                }
            } catch {
                await MainActor.run {
                    loadingFeed = false
                    feedError = error.localizedDescription
                }
            }
        }
    }

    private func connectRoom(_ room: LDNLobbyRoom) {
        if let ip = LanPeersLogic.normalize(room.hostIP) {
            applyPeers(ip)
            dismiss()
            return
        }
        let host = room.hostIP
        Task.detached(priority: .userInitiated) {
            let ip = LDNStore.resolveIPv4(host)
            await MainActor.run {
                if let ip {
                    applyPeers(ip)
                    dismiss()
                } else {
                    feedError = "Impossible de résoudre l'hôte \(host) en IPv4."
                }
            }
        }
    }

    private func applyPeers(_ peers: String, append: Bool = false) {
        let combined: String
        if append, let existing = GameSettingsFile.value(titleId, LanPeersLogic.key), !existing.isEmpty {
            combined = "\(existing), \(peers)"
        } else {
            combined = peers
        }
        guard let normalized = LanPeersLogic.normalize(combined) else { return }
        _ = GameSettingsFile.set(titleId, "lan_play", "1")
        _ = GameSettingsFile.set(titleId, LanPeersLogic.key, normalized)
        onApplyPeers(normalized)
    }
}
