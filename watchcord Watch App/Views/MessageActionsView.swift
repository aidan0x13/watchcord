import SwiftUI

struct MessageActionsView: View {
    @Environment(DiscordStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let message: Message
    let onReply: () -> Void

    @State private var editText = ""
    @State private var confirmDelete = false

    private static let quick = ["👍", "❤️", "😂", "😮", "😢", "🔥", "💀", "👀"]
    private var isMine: Bool { message.author.id == store.me?.id }

    var body: some View {
        List {
            Section {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 4), spacing: 4) {
                    ForEach(Self.quick, id: \.self) { e in
                        let mine = message.reactions?.first { $0.emoji.name == e && $0.emoji.id == nil }?.me ?? false
                        Button {
                            store.toggleReaction(message, emoji: PartialEmoji(id: nil, name: e, animated: nil))
                            dismiss()
                        } label: {
                            Text(e).font(.title3)
                                .frame(maxWidth: .infinity, minHeight: 34)
                                .background(mine ? Color.blurple.opacity(0.5) : .clear, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .listRowBackground(Color.clear)
            }

            if message.sendState == .sent {
                Button { onReply(); dismiss() } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
            }

            if isMine && message.sendState == .sent && !message.isSystem {
                TextField("Edit", text: $editText)
                    .onSubmit {
                        store.edit(message, content: editText)
                        dismiss()
                    }
                Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
            }

            Section {
                Text(message.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            }
        }
        .onAppear { editText = message.content }
        .confirmationDialog("Delete message?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                store.delete(message)
                dismiss()
            }
        }
    }
}
