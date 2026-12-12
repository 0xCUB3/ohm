import {
    type AnswerOfPageRequest,
    type AnswerOfQuery,
    type AppConfiguration,
    type Change,
    type EngineCommand,
    type EngineEvent,
    engineFingerprint,
    type EngineRegistration,
    fingerprint,
    type Intent,
    type PageRequest,
    type Query,
    readChange,
    readEngineCommand,
    readPageRequestAnswer,
    readQueryAnswer,
    WireWriter,
    writeAppConfiguration,
    writeEngineEvent,
    writeEngineRegistration,
    writeIntent,
    writePageRequest,
    writeQuery,
} from "@ohm/contracts";

import { CoreFailure } from "./CoreFailure";
import { CoreRejection } from "./CoreRejection";
import { CoreState } from "./CoreState";
import type { CoreReply, CoreTransport } from "./CoreTransport";
import { RegisteredEngine } from "./RegisteredEngine";
import { ReplyStatus } from "./ReplyStatus";
import type { ShellTransport } from "./ShellTransport";
import { UnreadableReply } from "./UnreadableReply";

// #region Types

/** An engine binding the interface runs: it receives the core's commands for its pages. */
export interface EngineBindingHandler {
    run(command: EngineCommand, engine: RegisteredEngine): void;
}

interface RegisteredBinding {
    readonly engine: RegisteredEngine;
    readonly handler: EngineBindingHandler;
}

// #endregion

/**
 * The interface's core: it sends intents and asks queries, and keeps the read
 * model current with every change the core publishes, those an intent answers
 * with and those the core starts itself.
 */
export class OhmKernel {
    // #region Variables

    /** The read model updated by every change batch the core publishes. */
    public readonly state = new CoreState();

    private readonly transport: CoreTransport;
    private readonly engines = new Map<bigint, RegisteredBinding>();

    // #endregion

    // #region Constructors

    private constructor(transport: CoreTransport) {
        this.transport = transport;
        transport.onChanges = (reply) => this.receiveChanges(reply);
        transport.onCommand = (handle, bytes) => this.receiveCommand(handle, bytes);
    }

    // #endregion

    // #region Actions - Starting

    /** Creates the native core over `transport` with `configuration` and returns its client. */
    public static async start(transport: CoreTransport, configuration: AppConfiguration): Promise<OhmKernel> {
        const core = new OhmKernel(transport);
        try {
            const writer = new WireWriter();
            writeAppConfiguration(writer, configuration);
            const reply = await transport.create(fingerprint, writer.toBytes());
            ReplyStatus.from(reply.status).verify(reply, "Creating the core");
            return core;
        } catch (error: unknown) {
            core.detach();
            throw error;
        }
    }

    /**
     * Puts the recovery checkpoint the last good launch kept in place of the
     * session file in `configuration`'s storage directory, as the Mac's
     * `restoreRecoveryCheckpoint` does, while no core has it open: only a
     * launch whose core could not open its session may. Throws the rejection
     * naming why it cannot, such as `RecoveryCheckpointUnusable`.
     */
    public static async restoreRecoveryCheckpoint(
        shell: ShellTransport,
        configuration: AppConfiguration,
        signal?: AbortSignal,
    ): Promise<void> {
        const writer = new WireWriter();
        writeAppConfiguration(writer, configuration);
        const reply = await shell.restoreSession(fingerprint, writer.toBytes(), signal);
        ReplyStatus.from(reply.status).verify(reply, "Restoring the recovery checkpoint");
    }

    private detach(): void {
        delete this.transport.onChanges;
        delete this.transport.onCommand;
    }

    // #endregion

    // #region Actions - Messages

    /** Sends an intent and answers the changes it published, which the read model already holds. */
    public async send(intent: Intent, signal?: AbortSignal): Promise<readonly Change[]> {
        const writer = new WireWriter();
        writeIntent(writer, intent);
        return this.applyBatch(await this.transport.dispatch(writer.toBytes(), signal), intent.$kind);
    }

    /** Applies the placement the shell committed while moving the engine page. */
    public async handoffPage(
        shell: ShellTransport,
        pageId: string,
        sourceWindowId: string,
        destinationWindowId: string,
    ): Promise<void> {
        const reply = await shell.handoffPage(pageId, sourceWindowId, destinationWindowId);
        this.applyBatch(reply, "Moving a page to another window");
    }

    /**
     * Sends an intent whose refusal changes nothing, as the Mac's sidebar
     * ignores one: what it asked of a tab or folder that went meanwhile simply
     * does not happen. Answers whether the core took it; anything but a
     * refusal is a fault worth seeing.
     */
    public async sendQuietly(intent: Intent): Promise<boolean> {
        try {
            await this.send(intent);
            return true;
        } catch (error) {
            if (error instanceof CoreRejection) return false;
            throw error;
        }
    }

    /**
     * Asks the core `question` and answers what it answered. A refusal
     * rejects as a CoreRejection for the caller to handle; an answer that
     * cannot be read is reported here, as an UnreadableReply naming the query.
     */
    public async query<Q extends Query>(question: Q, signal?: AbortSignal): Promise<AnswerOfQuery<Q>> {
        const writer = new WireWriter();
        writeQuery(writer, question);
        const reply = await this.transport.query(writer.toBytes(), signal);
        ReplyStatus.from(reply.status).verify(reply, question.$kind);
        return UnreadableReply.read(question.$kind, reply.bytes, (reader) => readQueryAnswer(question, reader));
    }

    /**
     * Asks a page's engine for view work directly, as `EnginePage` does on the
     * Mac: reload, find, zoom, the page's icon. The core never sees it.
     */
    public async request<R extends PageRequest>(request: R, signal?: AbortSignal): Promise<AnswerOfPageRequest<R>> {
        if (!this.transport.request)
            throw new CoreFailure(-1, `${request.$kind}: this host has no direct path to pages`);
        const writer = new WireWriter();
        writePageRequest(writer, request);
        const reply = await this.transport.request(writer.toBytes(), signal);
        ReplyStatus.from(reply.status).verifyOk(reply, request.$kind);
        return UnreadableReply.read(request.$kind, reply.bytes, (reader) => readPageRequestAnswer(request, reader));
    }

    // #endregion

    // #region Actions - Engines

    /** Registers an interface-hosted engine binding and returns the handle it reports events on. */
    public async registerEngine(
        registration: EngineRegistration,
        handler: EngineBindingHandler,
    ): Promise<RegisteredEngine> {
        const writer = new WireWriter();
        writeEngineRegistration(writer, registration);
        const reply = await this.transport.registerEngine(engineFingerprint, writer.toBytes());
        ReplyStatus.from(reply.status).verify(reply, "Registering an engine");
        const handle = UnreadableReply.read("Registering an engine", reply.bytes, (reader) => reader.readUInt64());
        const engine = new RegisteredEngine(handle, this);
        this.engines.set(handle, { engine, handler });
        return engine;
    }

    /**
     * Registers the engine the host carries, Chromium's binding in Ohm's own
     * Chromium, which receives the core's commands and reports by itself.
     */
    public async registerNativeEngine(registration: EngineRegistration): Promise<void> {
        const writer = new WireWriter();
        writeEngineRegistration(writer, registration);
        const reply = await this.transport.registerEngine(engineFingerprint, writer.toBytes());
        ReplyStatus.from(reply.status).verify(reply, "Registering the native engine");
    }

    /** Reports an engine event from `engine`, drains resulting core changes, and ends the host turn. */
    public async report(engine: RegisteredEngine, event: EngineEvent): Promise<void> {
        const writer = new WireWriter();
        writeEngineEvent(writer, event);
        const reply = await this.transport.report(engine.handle, writer.toBytes());
        ReplyStatus.from(reply.status).verifyOk(reply, event.$kind);
        // What the report changed waits for the next drain.
        let drainError: unknown;
        let drainFailed = false;
        try {
            this.applyBatch(await this.transport.drain(), "Drain");
        } catch (error: unknown) {
            drainFailed = true;
            drainError = error;
        }
        if (!drainFailed) {
            const ended = await this.transport.endTurn();
            ReplyStatus.from(ended.status).verifyOk(ended, "EndTurn");
            return;
        }
        try {
            const ended = await this.transport.endTurn();
            ReplyStatus.from(ended.status).verifyOk(ended, "EndTurn");
        } catch (endError: unknown) {
            globalThis.reportError(endError);
        }
        throw drainError;
    }

    // #endregion

    // #region Actions - Batches

    private receiveChanges(reply: CoreReply): void {
        try {
            this.applyBatch(reply, "Drain");
        } catch (error: unknown) {
            if (!(error instanceof UnreadableReply)) globalThis.reportError(error);
        }
    }

    private receiveCommand(handle: bigint, bytes: Uint8Array): void {
        const registered = this.engines.get(handle);
        if (!registered) return;
        let command: EngineCommand;
        try {
            command = UnreadableReply.read("EngineCommand", bytes, readEngineCommand);
        } catch {
            return;
        }
        registered.handler.run(command, registered.engine);
    }

    /**
     * Applies the changes `reply` carries, the core's answer to `what`, an
     * intent's kind or a drain. A refusal rejects as a CoreRejection for the
     * caller to handle; changes that cannot be read are reported here, as an
     * UnreadableReply naming `what`.
     */
    private applyBatch(reply: CoreReply, what: string): readonly Change[] {
        ReplyStatus.from(reply.status).verify(reply, what);
        const changes = UnreadableReply.read(what, reply.bytes, (reader) => reader.readList(() => readChange(reader)));
        this.state.apply(changes);
        return changes;
    }

    // #endregion
}
