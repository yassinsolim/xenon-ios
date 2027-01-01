import SwiftUI
import XenonIOS

struct CloudSavesView: View {
    enum Action: String {
        case upload = "Upload", download = "Download", verify = "Verify"
    }

    var live: LiveModel
    var library: GameLibrary
    @State private var revision = 0
    @State private var busy: String?
    @State private var checks: [String: SaveSync.Check] = [:]
    @State private var problem: String?
    @State private var asking: (action: Action, slot: SaveSlot)?

    var body: some View {
        Loading(key: "\(live.isDemo)", revision: revision) {
            try await live.saveSync().slots()
        } content: { all in
            if let problem { Text(problem).font(.footnote).foregroundStyle(Theme.warning) }
            SaveList(slots: all.slots, cloud: all.cloud, checks: checks, busy: busy,
                     title: { TitleChoice.name($0, library, live.card) }, act: ask)
        }
        .padding(.top, 4)
        .confirmationDialog(asking?.action == .upload ? "Replace the save in the cloud?" : "Replace the save on this device?",
                            isPresented: Binding { asking != nil } set: { if !$0 { asking = nil } }, titleVisibility: .visible,
                            presenting: asking) { asked in
            Button("Replace", role: .destructive) { run(asked.action, asked.slot) }
        } message: { asked in
            Text("“\(asked.slot.name)” is not the same in both places. The one that is replaced is lost.")
        }
    }

    /// Asks first if progress may be lost that is nowhere else.
    private func ask(_ action: Action, _ slot: SaveSlot) {
        if slot.canLoseProgress(action) {
            asking = (action, slot)
        } else {
            run(action, slot)
        }
    }

    private func run(_ action: Action, _ slot: SaveSlot) {
        busy = slot.id
        Task {
            do {
                let sync = try live.saveSync()
                checks[slot.id] = nil
                switch action {
                case .upload: try await sync.upload(slot)
                case .download: try await sync.download(slot)
                case .verify: checks[slot.id] = try await sync.verify(slot)
                }
                problem = nil
            } catch {
                problem = "\(slot.name): \(error.localizedDescription)"
            }
            busy = nil
            revision += 1
        }
    }
}

extension SaveSlot {
    func canLoseProgress(_ action: CloudSavesView.Action) -> Bool {
        switch action {
        case .upload: cloud != nil && status != .changedHere
        case .download: local != nil && status != .changedInCloud
        case .verify: false
        }
    }

    var actions: [CloudSavesView.Action] {
        var all: [CloudSavesView.Action] = []
        if local != nil, status != .synced, status != .tooLarge { all.append(.upload) }
        if cloud != nil, status != .synced { all.append(.download) }
        if cloud != nil, status != .tooLarge { all.append(.verify) }
        return all
    }
}

struct SaveList: View {
    var slots: [SaveSlot]
    var cloud: LiveSaves
    var checks: [String: SaveSync.Check] = [:]
    var busy: String?
    var title: (UInt32) -> String
    var act: (CloudSavesView.Action, SaveSlot) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Encrypted on this device. The server cannot read them.", systemImage: "lock.fill")
                        .foregroundStyle(Theme.emerald)
                    Spacer()
                    Text("\(cloud.saves.count) of \(cloud.maxSlots) saves · \(size(cloud.used)) of \(size(cloud.quota))")
                        .foregroundStyle(.secondary)
                }
                .font(.footnote)
                ProgressView(value: min(Double(cloud.used), Double(cloud.quota)), total: Double(max(cloud.quota, 1)))
            }
            if slots.isEmpty {
                EmptyNote(icon: "icloud", title: "No saves", text: "When a game has saved something, you can upload it here.")
            }
            ForEach(titles, id: \.self) { id in
                Text(title(id)).font(.headline)
                ForEach(slots.filter { $0.titleID == id }) { row($0) }
            }
        }
    }

    private var titles: [UInt32] {
        slots.reduce(into: []) { if $0.last != $1.titleID { $0.append($1.titleID) } } // sorted by title
    }

    private func row(_ slot: SaveSlot) -> some View {
        HStack(spacing: 12) {
            Image(systemName: slot.cloud == nil ? "internaldrive" : slot.local == nil ? "icloud" : "externaldrive.badge.icloud")
                .font(.title3).foregroundStyle(Theme.emerald).frame(width: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(slot.name).font(.subheadline.bold()).lineLimit(1)
                if let local = slot.local {
                    Text("Here: \(size(local.size)), \(local.modifiedAt.ago)").font(.caption).foregroundStyle(.secondary)
                }
                if let cloud = slot.cloud {
                    Text("Cloud: \(size(cloud.size)), \(Date(live: cloud.updatedAt).ago)").font(.caption).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            badge(slot)
            if busy == slot.id {
                ProgressView().controlSize(.small)
            } else {
                ForEach(slot.actions, id: \.self) { action in
                    Button(action.rawValue) { act(action, slot) }
                        .buttonStyle(.bordered).controlSize(.small)
                        .disabled(busy != nil)
                        .accessibilityLabel("\(action.rawValue) \(slot.name)")
                }
            }
        }
        .padding(12)
        .card()
    }

    private func badge(_ slot: SaveSlot) -> Badge {
        switch checks[slot.id] {
        case .same: return Badge(text: "Verified", icon: "checkmark.shield.fill", color: Theme.emerald)
        case .intact: return Badge(text: "Intact", icon: "checkmark.shield.fill", color: Theme.emerald)
        case .different: return Badge(text: "Different", icon: "notequal", color: Theme.warning)
        case nil: break
        }
        return switch slot.status {
        case .synced: Badge(text: "Up to date", icon: "checkmark.icloud.fill", color: Theme.emerald)
        case .notUploaded: Badge(text: "Not uploaded", icon: "icloud.slash", color: .gray)
        case .onlyInCloud: Badge(text: "Only in the cloud", icon: "icloud.fill", color: .cyan)
        case .changedHere: Badge(text: "Newer here", icon: "arrow.up.circle.fill", color: Theme.warning)
        case .changedInCloud: Badge(text: "Newer in the cloud", icon: "arrow.down.circle.fill", color: Theme.warning)
        case .changedInBoth: Badge(text: "Changed in both", icon: "exclamationmark.triangle.fill", color: Theme.danger)
        case .unverified: Badge(text: "Not compared", icon: "questionmark.circle", color: .gray)
        case .tooLarge: Badge(text: "Too large", icon: "exclamationmark.triangle.fill", color: Theme.danger)
        }
    }

    private func size(_ bytes: Int) -> String { bytes.formatted(.byteCount(style: .memory)) }
}
