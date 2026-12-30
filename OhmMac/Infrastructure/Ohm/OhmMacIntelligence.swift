import AppKit
import Foundation
import Observation
import OhmAgentRuntime
import OhmMemory

extension OhmIntelligenceHost {
    /// The Mac's Ohm: Ask runs here on the person's agents and drives the
    /// browser through `OhmOhmBrowserBridge`, and this Mac can host Device
    /// Link for its iPhone, iPad and other Macs.
    static func mac(_ application: BrowserMacApplication) -> OhmIntelligenceHost {
        OhmIntelligenceHost { [unowned application] in
            let browser = OhmOhmBrowserBridge(application: application)
            var host: OhmMacDeviceLinkHost?
            var localBackend: OhmMacAskBackend?
            var consolidation: MemoryConsolidationScheduler?
            let intelligence = OhmIntelligence(
                local: { bridge, memory in
                    bridge.installMacSleepObservers()
                    let backend = OhmMacAskBackend(browser: browser, memory: memory)
                    localBackend = backend
                    let writer = MemoryDistillationWriter(settings: backend.providerSettings)
                    let distiller = MemoryDistiller(memory: memory) { question, model, mayAsk in
                        await writer.answer(question, with: model, mayAsk: mayAsk)
                    }
                    memory.distiller = distiller
                    backend.onTurnStart = { [weak distiller] in distiller?.giveWay() }
                    consolidation = MemoryConsolidationScheduler(
                        application: application, memory: memory, distiller: distiller)
                    return backend
                },
                hosting: { bridge, ask in
                    host = OhmMacDeviceLinkHost(application: application, bridge: bridge, ask: ask)
                    return host
                },
                onMemoryPressure: {
                    await MainActor.run { browser.reapIdleAgentTabs(aggressively: true) }
                    await MainActor.run { consolidation?.distiller.relieveMemoryPressure() }
                    await localBackend?.relieveMemoryPressure()
                    await OhmMenuBarWatcher.shared.relieveMemoryPressure()
                    await ContextBlockStore.shared.relieveMemoryPressure()
                })
            consolidation?.start()
            intelligence.memory.onLearnPastChats = { [weak distiller = consolidation?.distiller] access in
                await distiller?.distillPastChatsPreview(limit: 25, spaceID: access.spaceID) ?? []
            }
            application.vault.isInFullAccess = { [weak ask = intelligence.ask] in
                OhmAskTrust.saved.dial == .handsFree || ask.map(hasFullAccessFolder) == true
            }
            followFullAccessFolders(of: intelligence.ask, vault: application.vault)
            localBackend?.makeOrchestrationHost = { [weak ask = intelligence.ask] threadID, turnID in
                ask?.orchestrationHost(for: threadID, turnID: turnID)
            }
            localBackend?.enqueueWakeHandler = {
                [weak ask = intelligence.ask] threadID, source, outcome, summary, taskIDs, prompt, mode, generation in
                guard let ask else { return }
                let notification = AskWakeNotification(
                    source: source, outcome: outcome, summary: summary, taskIDs: taskIDs)
                ask.enqueueWake(notification, prompt: prompt, in: threadID, mode: mode, generation: generation)
            }
            localBackend?.onBackgroundWorkChanged = { [weak ask = intelligence.ask] in
                ask?.notifyBackgroundWorkChanged()
            }
            // Show active same-chat watchers (freshSession == false) and one-shot timers as waiting;
            // keep standing fresh-session routines (like daily digests) out of the waiting bar.
            intelligence.ask.registerPendingWorkProvider(
                AskSessionStore.PendingWorkProvider(
                    id: "scheduled-tasks",
                    tasks: { [weak localBackend, weak ask = intelligence.ask] threadID in
                        guard let store = localBackend?.liveScheduledTaskStore else { return [] }
                        let fallbackStart =
                            ask?.threadMetadataSnapshot(threadID)?.turns.last?.finishedAt
                            ?? ask?.threadMetadataSnapshot(threadID)?.updatedAt
                            ?? Date.distantPast
                        return store.activeWaitingTasks(for: threadID).map { task in
                            AskPendingBackgroundTask(
                                id: task.id.uuidString, source: .scheduledTask, title: task.title,
                                startedAt: task.lastRunAt ?? fallbackStart)
                        }
                    },
                    cancelTask: { [weak localBackend] threadID, taskID in
                        guard let store = localBackend?.liveScheduledTaskStore, let uuid = UUID(uuidString: taskID),
                            let task = store.activeWaitingTasks(for: threadID).first(where: { $0.id == uuid })
                        else { return false }
                        if task.schedule.isOnce {
                            return
                                (try? store.delete(
                                    id: uuid, ownerThreadID: task.ownerThreadID, ownerSpaceID: task.ownerSpaceID))
                                != nil
                        }
                        return
                            (try? store.pause(
                                id: uuid, ownerThreadID: task.ownerThreadID, ownerSpaceID: task.ownerSpaceID)) != nil
                    },
                    cancelAll: { [weak localBackend] threadID in
                        guard let store = localBackend?.liveScheduledTaskStore else { return }
                        for task in store.activeWaitingTasks(for: threadID) {
                            if task.schedule.isOnce {
                                try? store.delete(
                                    id: task.id, ownerThreadID: task.ownerThreadID, ownerSpaceID: task.ownerSpaceID)
                            } else {
                                _ = try? store.pause(
                                    id: task.id, ownerThreadID: task.ownerThreadID, ownerSpaceID: task.ownerSpaceID)
                            }
                        }
                    }))
            intelligence.ask.registerPendingWorkProvider(
                AskSessionStore.PendingWorkProvider(
                    id: "handoff-watches",
                    tasks: { [weak localBackend] threadID in
                        (localBackend?.handoffWatchSnapshots(in: threadID) ?? []).map {
                            AskPendingBackgroundTask(
                                id: $0.id.uuidString, source: .monitor, title: $0.title, startedAt: $0.startedAt)
                        }
                    },
                    cancelTask: { [weak localBackend] threadID, taskID in
                        localBackend?.cancelHandoffWatch(id: taskID, in: threadID) == true
                    },
                    cancelAll: { [weak localBackend] in localBackend?.cancelAllHandoffWatches(in: $0) }))
            intelligence.ask.registerPendingWorkProvider(
                AskSessionStore.PendingWorkProvider(
                    id: "pr-watches",
                    tasks: { [weak localBackend] threadID in
                        (localBackend?.livePullRequestWatcher?.watches(forThread: threadID) ?? []).map {
                            let repository = $0.repository.split(separator: "/").last.map(String.init) ?? $0.repository
                            return AskPendingBackgroundTask(
                                id: $0.id.uuidString, source: .monitor, title: "\(repository) #\($0.prNumber)",
                                startedAt: $0.startedAt)
                        }
                    },
                    cancelTask: { [weak localBackend] threadID, taskID in
                        localBackend?.cancelPRWatch(id: taskID, in: threadID) == true
                    },
                    cancelAll: { [weak localBackend] in localBackend?.cancelAllPRWatches(in: $0) }))
            intelligence.ask.registerPendingWorkProvider(
                AskSessionStore.PendingWorkProvider(
                    id: "watched-commands",
                    tasks: { [weak localBackend] threadID in
                        (localBackend?.commandWatchSnapshots(in: threadID) ?? []).map {
                            AskPendingBackgroundTask(
                                id: $0.id.uuidString, source: .backgroundTask, title: $0.title,
                                startedAt: $0.startedAt, command: $0.command,
                                output: $0.output.isEmpty ? nil : $0.output)
                        }
                    },
                    cancelTask: { [weak localBackend] threadID, taskID in
                        localBackend?.cancelCommandWatch(id: taskID, in: threadID) == true
                    },
                    cancelAll: { [weak localBackend] in localBackend?.cancelAllCommandWatches(in: $0) }))
            intelligence.ask.registerPendingWorkProvider(
                AskSessionStore.PendingWorkProvider(
                    id: "watched-downloads",
                    tasks: { [weak localBackend] threadID in
                        (localBackend?.downloadWatchSnapshots(in: threadID) ?? []).map {
                            AskPendingBackgroundTask(
                                id: $0.id.uuidString, source: .download, title: $0.title,
                                startedAt: $0.startedAt, output: $0.progress)
                        }
                    },
                    cancelTask: { [weak localBackend] threadID, taskID in
                        localBackend?.cancelDownloadWatch(id: taskID, in: threadID) == true
                    },
                    cancelAll: { [weak localBackend] in localBackend?.cancelAllDownloadWatches(in: $0) }))
            intelligence.ask.registerPendingWorkProvider(
                AskSessionStore.PendingWorkProvider(
                    id: "harness-background-tasks",
                    tasks: { [weak localBackend] threadID in
                        (localBackend?.harnessBackgroundTasks(in: threadID) ?? []).map { task in
                            let source: AskWakeSource =
                                switch task.kind.lowercased() {
                                case "subagent", "local_agent", "remote_agent", "in_process_teammate",
                                    "local_workflow", "collabagenttoolcall":
                                    .delegatedTask
                                case "monitor": .monitor
                                case "timer": .scheduledTask
                                default: .backgroundTask
                                }
                            return AskPendingBackgroundTask(
                                id: task.id, source: source, title: task.title, startedAt: task.startedAt,
                                command: task.command, output: task.output)
                        }
                    },
                    cancelTask: { [weak localBackend] threadID, taskID in
                        localBackend?.cancelHarnessBackgroundTask(id: taskID, in: threadID) == true
                    },
                    cancelAll: { [weak localBackend] in localBackend?.cancelAllHarnessBackgroundTasks(in: $0) }))
            // Stopping a chat's turn ends what it watches, though not what it scheduled.
            intelligence.ask.orchestration.onCancelAllBackgroundTasks = { [weak localBackend] in
                localBackend?.cancelAllTrackedBackgroundTasks(in: $0)
            }
            localBackend?.scheduledTaskDeliverer = { [weak ask = intelligence.ask] task in
                guard let ask else { return false }
                return await ask.deliverScheduledTask(task)
            }
            localBackend?.installCancellationGenerationProvider { [weak ask = intelligence.ask] threadID in
                ask?.currentCancellationGeneration(for: threadID) ?? 1
            }
            localBackend?.secretAttributionProvider = { [weak ask = intelligence.ask] threadID in
                guard let thread = ask?.threadMetadata(threadID) else { return (nil, nil, nil) }
                let provider = thread.providerID.flatMap { ask?.provider($0)?.title } ?? thread.providerID
                return (thread.title, provider, thread.workspaceName)
            }
            localBackend?.onSecretRequestChanged = { [weak ask = intelligence.ask] threadID, request in
                let prompt = request.map { req in
                    BrowserAskSecretPrompt(
                        id: req.requestID,
                        label: req.title,
                        reason: req.reason,
                        fields: req.fields.map {
                            BrowserAskSecretPrompt.Field(
                                name: $0.name, label: $0.label, placeholder: $0.placeholder, secret: $0.isSecret,
                                isOptional: $0.isOptional)
                        },
                        threadTitle: req.threadTitle,
                        providerName: req.providerName,
                        workspaceName: req.workspaceName,
                        deliveryDescription: nil,
                        ttlSeconds: req.ttlSeconds,
                        url: nil)
                }
                ask?.setPendingSecretPrompt(prompt, for: threadID)
            }
            intelligence.ask.onQuit = { [weak localBackend] in localBackend?.suspendBackgroundCommands() }
            intelligence.ask.answerSecretPrompt = { [weak localBackend] requestID, values, approved in
                localBackend?.answerSecret(requestID: requestID, values: values, approved: approved)
            }
            localBackend?.onQuestionRequestChanged = { [weak ask = intelligence.ask] threadID, request in
                ask?.setPendingQuestion(request, for: threadID)
            }
            localBackend?.windowIDProvider = { [weak application, weak ask = intelligence.ask] threadID in
                guard let application else { return nil }
                let thread = ask?.threadMetadata(threadID)
                let targetTabID =
                    thread?.boundTabID ?? ask?.chatsBesideTabs.first { $0.value == threadID }?.key
                let targetSpaceID =
                    thread?.spaceID
                    ?? targetTabID.flatMap { application.browser.core.state.spaceID(forTab: $0) }
                if let targetSpaceID {
                    let candidates = application.normalWindowModels(over: targetSpaceID)
                    if let targetTabID,
                        let hostingTab = candidates.first(where: {
                            $0.browser.selectedTabID(in: targetSpaceID) == targetTabID
                        })
                    {
                        return hostingTab.browser.windowID
                    }
                    if let showingSpace = candidates.first(where: { $0.browser.selectedSpaceID == targetSpaceID }) {
                        return showingSpace.browser.windowID
                    }
                    if let first = candidates.first {
                        return first.browser.windowID
                    }
                }
                return application.stackedWindowIDs.first
            }
            intelligence.ask.sendChat = { [weak host] in
                await host?.send($0) ?? .refused(String(localized: "Agents are closing."))
            }
            intelligence.ask.openLink = {
                browser.openLink($0, from: $1, inBackground: NSEvent.modifierFlags.contains(.command))
            }
            intelligence.ask.readFolder = WorkspaceFolderFacts.facts
            return intelligence
        }
    }

    // MARK: - Actions - Full Access

    /// Whether the person gave agents Full Access in one of this Mac's folders, whatever they chose for the Mac.
    private static func hasFullAccessFolder(_ ask: AskSessionStore) -> Bool {
        ask.folders.values.contains { $0.settings.dial == .handsFree }
    }

    /// The owner's approval to sign in ends with the last folder in Full Access, as it does with the Mac's own.
    private static func followFullAccessFolders(
        of ask: AskSessionStore, vault: OhmAgentVaultController, wasOn: Bool? = nil
    ) {
        let isOn = hasFullAccessFolder(ask)
        if let wasOn, wasOn != isOn { vault.fullAccess.modeChanged(asks: false) }
        withObservationTracking {
            _ = hasFullAccessFolder(ask)
        } onChange: { [weak ask, weak vault] in
            Task { @MainActor in
                guard let ask, let vault else { return }
                followFullAccessFolders(of: ask, vault: vault, wasOn: isOn)
            }
        }
    }
}

extension BrowserMacApplication {
    /// Ohm's Ask and Device Link, or nil until the person first opens Ask or
    /// turns on hosting.
    var intelligence: OhmIntelligence? { ohm.intelligence }

    /// Opens the Ask tab in the Space `browser` shows, making Ohm's
    /// intelligence first.
    func openAsk(in browser: BrowserStore) {
        ohm.activate()
        browser.openAsk()
    }

    /// Ends every agent process Ask started and its socket at once, as the
    /// app quits; nothing waits for the agents to finish. Their turns are saved for the next launch first, before an
    /// agent's end can look like a failure.
    func stopOhm() {
        guard let intelligence else { return }
        intelligence.ask.suspendForRestart()
        SubprocessLifecycle.terminateAllTrackedProcessGroupsSynchronously()
        Task { await ohm.shutdown() }
    }
}
