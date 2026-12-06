//
//  CommsFeedView.swift
//  CommsDeck
//
//  Center column when "Comms" is selected (Slide 05 — "Know where each note went"):
//    - Filter bar (Pilot, All, Waiting, Quiet, Local) + optional active seat filter pill
//    - Chronological message timeline with sender -> recipient badges & live receipt status
//    - Bottom composer with the elected Pilot route, Quiet / Local toggles, and Send button
//

import AppKit
import CommsDeckCore
import SwiftUI

/// Chronological message timeline and Pilot composer.
struct CommsFeedView: View {

    @ObservedObject var model: DeckViewModel
    @StateObject private var pilotPicker = PilotPickerPresentation()
    /// Height of the open Warp Core, including its title row. Remembered across launches.
    @AppStorage("warpCoreHeight") private var warpCoreHeight = WarpCoreSplit.standard
    @GestureState private var warpResizeOffset: CGFloat = 0
    /// Composer's "what leaves this Mac" disclosure. Collapsed by default. (An object rather
    /// than `@State`, which needs the SwiftUI macro plugin this package does not build with.)
    @StateObject private var draftDisclosure = DraftDisclosureState()

    private final class DraftDisclosureState: ObservableObject {
        @Published var isExpanded = false
    }

    private var isDraftDisclosureExpanded: Bool { draftDisclosure.isExpanded }

    /// A marker after the last note, so the feed can open at the bottom.
    static let feedEndID = "comms-feed-end"

    var body: some View {
        GeometryReader { proxy in
            let restingHeight = WarpCoreSplit.shownHeight(stored: warpCoreHeight, in: proxy.size.height)
            let shown = WarpCoreSplit.shownHeight(stored: restingHeight + warpResizeOffset, in: proxy.size.height)
            VStack(spacing: 0) {
                feedHeader
                Divider().overlay(DeckTheme.subtleBorder)
                WarpCoreStrip(model: model, picker: pilotPicker)
                    .frame(maxWidth: .infinity, maxHeight: shown, alignment: .top)
                    .frame(height: shown)
                WarpCoreSplitter()
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .updating($warpResizeOffset) { value, offset, _ in
                                offset = value.translation.height
                            }
                            .onEnded { value in
                                warpCoreHeight = WarpCoreSplit.shownHeight(
                                    stored: restingHeight + value.translation.height,
                                    in: proxy.size.height
                                )
                            }
                    )
                missionCenter(width: proxy.size.width)
                    .frame(minHeight: WarpCoreSplit.minimumFeed, maxHeight: .infinity)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
            .background(DeckTheme.canvasBackground)
        }
    }

    // MARK: - Mission Control center

    /// Under the Warp Core: chat on the left, the task board on the right. Below
    /// `MissionSplit.sideBySideWidth` of center width, chat stacks above the board.
    @ViewBuilder
    private func missionCenter(width: CGFloat) -> some View {
        if width >= MissionSplit.sideBySideWidth {
            HStack(spacing: 0) {
                chatColumn
                    .frame(minWidth: MissionSplit.minimumChat, maxWidth: .infinity)
                Divider().overlay(DeckTheme.subtleBorder)
                missionTaskBoard
                    .frame(width: MissionSplit.boardWidth(for: width))
            }
        } else {
            VStack(spacing: 0) {
                chatColumn
                    .frame(maxHeight: .infinity)
                Divider().overlay(DeckTheme.subtleBorder)
                missionTaskBoard
                    .frame(maxHeight: .infinity)
            }
        }
    }

    /// The chat timeline with its composer under it.
    private var chatColumn: some View {
        VStack(spacing: 0) {
            timelineBody
                .frame(minHeight: WarpCoreSplit.minimumFeed, maxHeight: .infinity)
            Divider().overlay(DeckTheme.subtleBorder)
            composerPanel
        }
    }

    /// The same task board the Tasks destination shows.
    private var missionTaskBoard: some View {
        ScrollView {
            TaskBoardView(model: model)
                .padding(16)
        }
        .background(DeckTheme.canvasBackground)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Task board"))
    }

    // MARK: - Header

    private var feedHeader: some View {
        HStack(spacing: 10) {
            Button {
                model.isSidebarVisible.toggle()
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Toggle Left Sidebar")

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(DeckSection.comms.title)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    if let seatID = model.focusedSeatID {
                        let descriptor = Seats.descriptor(for: seatID)
                        Text("• \(descriptor.displayName)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DeckTheme.color(for: descriptor.accent))
                    }
                }
                Text("Chronological local relay • \(model.filteredEntries.count) note(s)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Button {
                model.isInspectorVisible.toggle()
            } label: {
                Image(systemName: "sidebar.right")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Toggle Delivery Inspector")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    // MARK: - Chronological Message Feed

    private func showsProgress(for seat: String) -> Bool {
        model.focusedSeatID == nil || model.focusedSeatID == seat
    }

    @ViewBuilder
    private var timelineBody: some View {
        let hasProgress = model.workingSeats.contains(where: showsProgress(for:))
        if model.filteredEntries.isEmpty && !hasProgress {
            emptyFeedState
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(model.filteredEntries) { entry in
                            noteCard(entry)
                                .id(entry.id)
                        }
                        ForEach(model.runtimes.map(\.turn), id: \.seat) { turn in
                            GrokTurnRow(
                                grok: turn,
                                scrollProxy: proxy,
                                isVisible: showsProgress(for: turn.seat)
                            )
                        }
                        Color.clear
                            .frame(height: 1)
                            .id(Self.feedEndID)
                    }
                    .padding(16)
                }
                .modifier(FeedStartsAtBottom())
                .onAppear { scrollFeedToBottom(proxy) }
                .onChange(of: model.commsScrollRequest) { _ in
                    scrollFeedToBottom(proxy)
                }
            }
        }
    }

    /// Shows the latest note. Called when Comms appears and whenever it is chosen again.
    private func scrollFeedToBottom(_ proxy: ScrollViewProxy) {
        let endID = Self.feedEndID
        let lastID = model.filteredEntries.last?.id
        proxy.scrollTo(endID, anchor: .bottom)
        Task { @MainActor in
            await Task.yield()
            if let lastID { proxy.scrollTo(lastID, anchor: .bottom) }
            proxy.scrollTo(endID, anchor: .bottom)
        }
    }

    private var emptyFeedState: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 16)
            Image(systemName: model.entries.isEmpty && model.activePilotSeat == nil ? "circle.dashed" : "tray")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)

            Text(model.entries.isEmpty ? "No notes in the local relay yet" : "No notes match the current filter")
                .font(.headline)

            if model.entries.isEmpty {
                Text(model.activePilotSeat == nil ? "A pilot will be assigned when an agent is ready." : "Send a note to the pilot below.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Load Sample Crew Flow") {
                    model.seedSampleSprintFlow()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            Spacer(minLength: 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private func noteCard(_ entry: TimelineEntry) -> some View {
        let isSelected = (model.selectedEntry?.id == entry.id)
        let sender = Seats.descriptor(for: entry.note.from)
        let senderColor = DeckTheme.color(for: sender.accent)

        let hasTrace = model.hasTrace(entry.id)
        let isExpanded = model.isExpanded(entry.id)

        return VStack(alignment: .leading, spacing: 0) {
          Button {
            model.selectedNoteID = entry.id
            // A reply that kept its reasoning opens and closes when clicked.
            if hasTrace {
                withAnimation(.easeInOut(duration: 0.2)) { model.toggleExpanded(entry.id) }
            }
          } label: {
            VStack(alignment: .leading, spacing: 8) {
                // Top metadata line: clock time, Sender -> Recipients, flags, receipt pill.
                HStack(spacing: 6) {
                    Text(entry.note.shortClockTime)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)

                    Label(sender.displayName, systemImage: sender.symbolName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(senderColor)

                    Image(systemName: "arrow.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)

                    recipientSummaryView(for: entry.note)

                    Spacer(minLength: 4)

                    if entry.note.quiet {
                        badgePill(text: "Quiet", color: .teal)
                    }
                    if entry.note.isPrivate {
                        badgePill(text: "Local", color: .indigo)
                    }

                    deliveryStatusPill(for: entry.report)
                }

                // Message body
                if !entry.note.text.isEmpty {
                    Text(entry.note.text)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if hasTrace {
                    reasoningHint(expanded: isExpanded, color: senderColor)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)

          if !entry.note.attachments.isEmpty {
              noteAttachmentsRow(entry.note)
                  .padding(.horizontal, 12)
          }

          // Copy and delete, at the foot of every message.
          HStack(spacing: 14) {
              Spacer()
              let copied = model.copiedMessageID == entry.id
              Button {
                  model.copyMessage(entry.id)
              } label: {
                  Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                      .font(.caption2.weight(.medium))
              }
              .buttonStyle(.plain)
              .foregroundStyle(copied ? Color.green : Color.secondary)
              .help("Copy this message")

              Button {
                  model.confirmAndDeleteMessage(entry.id)
              } label: {
                  Image(systemName: "trash")
                      .font(.caption)
              }
              .buttonStyle(.plain)
              .foregroundStyle(Color.red)
              .help("Delete this message")
          }
          .padding(.horizontal, 12)
          .padding(.bottom, 8)

          if isExpanded, let trace = model.trace(for: entry.id) {
              Divider().overlay(DeckTheme.subtleBorder)
              reasoningPanel(trace, noteID: entry.id)
                  .padding(12)
                  .transition(.opacity)
          }
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? DeckTheme.selectedCardBackground : DeckTheme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isSelected ? DeckTheme.accentBorder : DeckTheme.subtleBorder, lineWidth: 1)
        )
        .contextMenu {
            Button("Copy Message") { model.copyMessage(entry.id) }
            Button("Delete Message\u{2026}", role: .destructive) { model.confirmAndDeleteMessage(entry.id) }
        }
    }

    // MARK: - Reasoning

    /// The line at the foot of a reply that kept its reasoning.
    private func reasoningHint(expanded: Bool, color: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 9, weight: .bold))
            Image(systemName: "lightbulb")
                .font(.caption2)
            Text(expanded ? "Hide reasoning" : "Show reasoning")
                .font(.caption2.weight(.medium))
        }
        .foregroundStyle(color.opacity(0.9))
    }

    /// The steps Grok took and what it was thinking, opened under its reply.
    private func reasoningPanel(_ trace: GrokTurnTrace, noteID: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("How it got there")
                    .font(.caption.weight(.semibold))
                Text(trace.summaryLine)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                let copied = model.copiedNoteID == noteID
                Button {
                    model.copyReasoning(noteID)
                } label: {
                    Label(copied ? "Copied" : "Copy to clipboard",
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(copied ? .green : nil)
                .help("Copy the steps and reasoning as plain text")
            }

            if !trace.steps.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(trace.steps.enumerated()), id: \.offset) { _, step in
                        // UX-02: the stored outcome in the shared words; unknown stays "Not recorded".
                        let status = DeliveryStatus(stepOutcome: step.outcome)
                        let word = status?.label ?? "Not recorded"
                        // UX-02: a failed step always names a next step, on the row and in VoiceOver.
                        let nextStepText = DeliveryStatusLine.stepNextStepText(outcome: step.outcome, detail: step.detail)
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: status?.symbolName ?? "circle.dashed")
                                .font(.caption2)
                                .foregroundStyle(status?.tint ?? Color.secondary)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(step.label)
                                    .font(.caption)
                                Text(word)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(status?.tint ?? Color.secondary)
                                if let detail = step.detail {
                                    Text(detail)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                if let nextStepText {
                                    Text(nextStepText)
                                        .font(.caption2)
                                        .foregroundStyle(.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(DeliveryStatusLine.stepRowAccessibilityLabel(
                            label: step.label, outcome: step.outcome, detail: step.detail)))
                    }
                }
            }

            if !trace.reasoning.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Reasoning")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ScrollView {
                        Text(trace.reasoning)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 240)
                    if trace.isReasoningCut {
                        Text("Cut: the reasoning was longer than the app keeps.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            } else if trace.steps.isEmpty {
                Text("Nothing was recorded for this reply.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func recipientSummaryView(for note: Note) -> some View {
        let recipients = note.recipientSeats
        return HStack(spacing: 4) {
            ForEach(Array(recipients.prefix(3)), id: \.self) { seatID in
                let desc = Seats.descriptor(for: seatID)
                Text(desc.displayName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(DeckTheme.color(for: desc.accent))
            }
            if recipients.count > 3 {
                Text("+\(recipients.count - 3)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// UX-02: the pill shows the stored stage word (Queued / Delivered) with its
    /// icon and stored time; VoiceOver reads the same words.
    private func deliveryStatusPill(for report: NoteDeliveryReport) -> some View {
        let line = report.statusLine
        let color = line.status.tint
        return HStack(spacing: 4) {
            Image(systemName: line.status.symbolName)
                .font(.system(size: 10))
                .accessibilityHidden(true)
            Text(line.text())
                .font(.caption2.monospacedDigit().weight(.medium))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(color.opacity(0.16))
        .foregroundStyle(color)
        .clipShape(Capsule())
        .help(line.accessibilityText(seconds: true))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(line.accessibilityText()))
    }

    private func badgePill(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.18))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    // MARK: - Attachments

    /// The files on a sent note. Clicking one shows the app's copy in Finder.
    private func noteAttachmentsRow(_ note: Note) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(note.attachments, id: \.name) { attachment in
                    Button {
                        model.revealAttachment(attachment, noteID: note.id)
                    } label: {
                        attachmentChipLabel(name: attachment.name, detail: attachment.sizeText)
                    }
                    .buttonStyle(.plain)
                    .help("Show \(attachment.name) in Finder")
                }
            }
        }
    }

    /// Files attached to the draft, each with a remove button.
    private var draftAttachmentsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(model.draftAttachments, id: \.self) { url in
                    HStack(spacing: 4) {
                        attachmentChipLabel(name: url.lastPathComponent, detail: nil)
                        Button {
                            model.removeDraftAttachment(url)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Remove \(url.lastPathComponent)")
                    }
                }
            }
        }
    }

    private func attachmentChipLabel(name: String, detail: String?) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "doc")
                .font(.system(size: 10))
            Text(name)
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
            if let detail {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: 260)
        .background(Capsule().fill(DeckTheme.cardBackground))
        .overlay(Capsule().stroke(DeckTheme.subtleBorder, lineWidth: 1))
    }

    /// Accepts files dropped on the composer.
    private func acceptDroppedFiles(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier("public.file-url") }
        guard !fileProviders.isEmpty else { return false }
        for provider in fileProviders {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, url.isFileURL else { return }
                DispatchQueue.main.async { model.addDraftAttachments([url]) }
            }
        }
        return true
    }

    // MARK: - Bottom Composer ("Compose with intent")

    private var composerRoute: some View {
        let pilot = model.pilotDescriptor
        let color = model.pilotAccent
        return HStack(spacing: 8) {
            Text("To:")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Button {
                pilotPicker.open(.composer)
            } label: {
                Label(pilot.map { "\($0.displayName) · pilot" } ?? "No pilot",
                      systemImage: pilot?.symbolName ?? "circle.dashed")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(color)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(color.opacity(pilot == nil ? 0.06 : 0.24), in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(color.opacity(0.8),
                                               style: StrokeStyle(lineWidth: 1, dash: pilot == nil ? [3, 3] : []))
                    }
            }
            .buttonStyle(.plain)
            .help("Show Pilot and crew status")
            .popover(isPresented: pilotPicker.binding(for: .composer), arrowEdge: .top) {
                PilotPickerView(model: model, picker: pilotPicker)
            }

            // UI-03: who receives this draft and whether it stays on this Mac, before Send.
            Label(
                ComposerDestination.summary(agentName: pilot?.displayName, isPrivate: model.draftPrivate, quiet: model.draftQuiet),
                systemImage: ComposerDestination.symbol(isPrivate: model.draftPrivate)
            )
            .font(.caption2)
            .foregroundStyle(model.draftPrivate ? Color.indigo : Color.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .accessibilityLabel("Destination")
            .accessibilityValue(ComposerDestination.summary(agentName: pilot?.displayName, isPrivate: model.draftPrivate, quiet: model.draftQuiet))

            if pilot == nil {
                Button("Show Warp Core") {
                    pilotPicker.open(.core)
                }
                .buttonStyle(.link)
                .font(.caption)
            }
        }
    }

    private var canSendToPilot: Bool {
        model.activePilotSeat != nil && model.canSendDraft
    }

    private func sendToPilot() {
        guard canSendToPilot else { return }
        model.sendDraft()
    }

    private var composerPanel: some View {
        VStack(alignment: .leading, spacing: 9) {
            composerRoute

            if !model.draftAttachments.isEmpty {
                draftAttachmentsRow
            }

            // SEC-12: what leaves this Mac, shown before the owner presses Send.
            // Collapsed by default; expanding shows every line, still above Send.
            if let disclosure = model.draftDisclosure {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        withAnimation(.easeOut(duration: 0.15)) { draftDisclosure.isExpanded.toggle() }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: isDraftDisclosureExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .frame(width: 10)
                            Label(disclosure.headline, systemImage: disclosure.lines(.cloudInference).isEmpty ? "lock.fill" : "icloud.and.arrow.up")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(disclosure.lines(.cloudInference).isEmpty ? Color.secondary : Color.orange)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(isDraftDisclosureExpanded ? "Hide what leaves this Mac" : "Show what leaves this Mac")
                    .accessibilityLabel("What leaves this Mac")
                    .accessibilityValue(isDraftDisclosureExpanded ? "Expanded" : "Collapsed")

                    if isDraftDisclosureExpanded {
                        OutboundDisclosureView(disclosure: disclosure)
                    }
                }
            }

            // Message input + send button
            HStack(alignment: .bottom, spacing: 8) {
                Button {
                    model.chooseDraftAttachments()
                } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 14, weight: .semibold))
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(DeckTheme.cardBackground)
                        )
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Attach files for the agents to review. You can also drop files here.")

                TextField(model.pilotDescriptor.map { "Message \($0.displayName)…" } ?? "Waiting for a pilot…", text: $model.draftText, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...4)
                    .padding(9)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(DeckTheme.cardBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(DeckTheme.subtleBorder, lineWidth: 1)
                    )
                    .onSubmit {
                        sendToPilot()
                    }

                Button {
                    sendToPilot()
                } label: {
                    Label("Send", systemImage: "arrow.up.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(canSendToPilot ? DeckTheme.brandPurple : DeckTheme.cardBackground)
                        )
                        .foregroundStyle(canSendToPilot ? Color.white : Color.secondary)
                }
                .buttonStyle(.plain)
                .disabled(!canSendToPilot)
                .keyboardShortcut(.defaultAction)
            }

            // Intent options + feedback status
            HStack(spacing: 14) {
                Toggle("Quiet (FYI — don't wake)", isOn: $model.draftQuiet)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("Private (hold on this Mac, send to no agent)", isOn: $model.draftPrivate)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("A private note is stored on this Mac only and is never given to an agent or its provider.")

                Spacer(minLength: 4)

                if !model.statusBanner.isEmpty {
                    Text(model.statusBanner)
                        .font(.caption2)
                        .foregroundStyle(model.statusIsError ? Color.red : Color.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(14)
        .background(DeckTheme.canvasBackground)
        .onDrop(of: ["public.file-url"], isTargeted: nil) { providers in
            acceptDroppedFiles(providers)
        }
    }
}

/// How tall the open Warp Core may be, so a drag always leaves room for the notes and the composer.
private enum WarpCoreSplit {
    static let minimum: CGFloat = 120
    static let standard: CGFloat = 276
    static let minimumFeed: CGFloat = 48
    /// Header, composer, and the notes' smallest height, kept outside the Warp Core.
    static let reserved: CGFloat = 260

    static func shownHeight(stored: CGFloat, in available: CGFloat) -> CGFloat {
        let upper = max(minimum, available - reserved)
        return min(max(stored, minimum), upper)
    }
}

/// Mission Control's center split under the Warp Core: chat beside the task board when wide enough.
private enum MissionSplit {
    /// Below this center width, chat stacks above the board.
    static let sideBySideWidth: CGFloat = 720
    static let minimumChat: CGFloat = 360

    static func boardWidth(for width: CGFloat) -> CGFloat {
        min(max(width * 0.42, 320), 520)
    }
}

/// The line under the Warp Core. Drag it to resize the core and the notes.
private struct WarpCoreSplitter: View {
    var body: some View {
        ZStack {
            Color.clear
                .frame(height: 7)
            Rectangle()
                .fill(DeckTheme.subtleBorder)
                .frame(height: 1)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .help("Drag to resize the Warp Core")
        .accessibilityLabel("Resize Warp Core")
        .onHover { hovering in
            if hovering {
                NSCursor.resizeUpDown.set()
            } else {
                NSCursor.arrow.set()
            }
        }
    }
}

/// Opens the feed at the latest note on macOS 14 and later. Older systems scroll in `onAppear`.
private struct FeedStartsAtBottom: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 14, *) {
            content.defaultScrollAnchor(.bottom)
        } else {
            content
        }
    }
}
