// VoidrauVPN — VLESS-over-WebSocket Cloudflare Worker.
//
// This Worker belongs to the user who deploys it: it is uploaded from the
// app with the user's own Cloudflare API token, and its only setting is the
// ENV binding — base64 JSON {v, id, pips, fb} — where `id` is the VLESS UUID
// generated on the device, `pips` is the user's own list of proxy IPs and
// `fb` is the user's own fallback site.
//
// The relay logic follows the public VLESS-over-WebSocket pattern (the same
// approach BPB-VPN's worker.js uses, GPLv3 — re-implemented here with our
// own comments and structure; see the app README/CHANGELOG). Two deliberate
// differences from that reference:
//   * No hardcoded fallback proxy host: when the direct connection fails and
//     the user supplied no proxy IPs, the connection fails honestly instead
//     of silently routing through a third party's host.
//   * No branding, no bundled UUID, domain or key of any kind.
//
// TCP only: the client resolves DNS over DoH through TCP and never asks the
// Worker for UDP.

import { connect } from 'cloudflare:sockets';

const WS_READY_STATE_OPEN = 1;
const WS_READY_STATE_CLOSING = 2;

// Early data rides in the Sec-WebSocket-Protocol header (base64url of the
// VLESS header plus the first payload bytes, typically a TLS ClientHello).
// 32k characters (~24 KiB decoded) is far above anything a real client
// sends there; anything bigger is rejected instead of decoded.
const MAX_EARLY_DATA_CHARS = 32768;

// Client bytes that arrive after the first payload but before the direct
// connection has proved itself (first byte back) are held, not forwarded,
// so they can be replayed after the first payload if the direct connection
// fails and the retry through a proxy IP takes over. The cap bounds that
// hold: past it the bytes are committed to the direct connection and a
// later failure can no longer be retried (the stream could not be replayed
// whole).
const MAX_PENDING_BYTES = 256 * 1024;

// The hold above is also time-bounded: a server waiting for the rest of a
// split request must not deadlock against a client waiting for its reply.
// After this long with no byte back and no failure, held bytes are committed
// to the direct connection (and a later failure is no longer retryable).
// A connection whose whole request fit in the first payload never holds
// anything, so its retry window is unaffected.
const PENDING_HOLD_MS = 1000;

const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

export default {
    async fetch(request, env, ctx) {
        try {
            const settings = readSettings(env);
            if (!settings) return new Response('Not found', { status: 404 });

            const upgrade = request.headers.get('Upgrade');
            if (upgrade && upgrade.toLowerCase() === 'websocket') {
                return vlessOverWS(request, settings);
            }
            return fallback(request, settings);
        } catch {
            return new Response('Internal error', { status: 500 });
        }
    },
};

// Reads the ENV binding: base64 of JSON {v: 1, id, pips, fb}. Returns null
// when the binding is missing or malformed, so an undeployed or misbound
// Worker answers 404 instead of relaying for anyone. The id must be a
// canonical UUID: anything else could never match a VLESS header anyway,
// and accepting it would only mask a broken deployment.
function readSettings(env) {
    try {
        if (!env || typeof env.ENV !== 'string' || !env.ENV) return null;
        const data = JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(env.ENV), (c) => c.charCodeAt(0))));
        if (!data || data.v !== 1 || typeof data.id !== 'string') return null;
        const id = data.id.trim().toLowerCase();
        if (!UUID_PATTERN.test(id)) return null;
        const pips = (Array.isArray(data.pips) ? data.pips : [])
            .map((s) => String(s).trim())
            .filter(Boolean);

        return {
            id,
            pips,
            fb: String(data.fb || '').trim(),
        };
    } catch {
        return null;
    }
}

// Plain HTTP requests are not the VPN: serve the user's fallback site when
// one is configured, otherwise 404. The fallback never reveals that this
// Worker is a relay.
async function fallback(request, settings) {
    if (settings.fb) {
        try {
            const target = new URL(settings.fb);
            const url = new URL(request.url);
            url.protocol = target.protocol;
            url.hostname = target.hostname;
            url.port = target.port;
            return fetch(new Request(url, request));
        } catch {
            // Fall through to the default page.
        }
    }
    return new Response('Not found', { status: 404, headers: { 'Content-Type': 'text/plain' } });
}

async function vlessOverWS(request, settings) {
    const webSocketPair = new WebSocketPair();
    const [client, webSocket] = Object.values(webSocketPair);
    webSocket.accept();
    webSocket.binaryType = 'arraybuffer';

    const earlyDataHeader = request.headers.get('sec-websocket-protocol') || '';
    const readableWebSocketStream = makeReadableWebSocketStream(webSocket, earlyDataHeader);

    const outbound = makeOutbound(webSocket, settings);
    let headerParsed = false;

    readableWebSocketStream
        .pipeTo(new WritableStream({
            async write(chunk) {
                if (headerParsed) {
                    await outbound.write(chunk);
                    return;
                }
                headerParsed = true;
                const header = parseVlessHeader(chunk, settings.id);
                if (header.hasError) throw new Error(header.message);
                // Awaited, so a payload frame that follows the header frame
                // (early data and first payload in separate frames) cannot
                // reach the remote socket before the header is parsed and
                // the first payload is on its way.
                await outbound.start(header, chunk.slice(header.rawDataIndex));
            },
            close() {
                outbound.close();
            },
            abort() {
                outbound.close();
            },
        }))
        .catch(() => outbound.close());

    // Browsers drop a WebSocket whose subprotocol (Xray's early data) isn't echoed back.
    const headers = earlyDataHeader ? { 'Sec-WebSocket-Protocol': earlyDataHeader } : undefined;
    return new Response(null, { status: 101, webSocket: client, headers });
}

// VLESS header: [version 1B][uuid 16B][addon length 1B][command 1B][port 2B]
// [address type 1B][address][...]. Only TCP (command 1) is accepted. Every
// field is bounds-checked against the actual buffer: a truncated or lying
// header is an explicit error, never a short slice read as a shorter
// address or a DataView read past the end.
function parseVlessHeader(buffer, userId) {
    if (!(buffer instanceof ArrayBuffer) || buffer.byteLength < 24) {
        return { hasError: true, message: 'invalid data' };
    }

    const bytes = new Uint8Array(buffer);
    const length = bytes.byteLength;
    const version = bytes.slice(0, 1);
    if (version[0] !== 0) return { hasError: true, message: `invalid version ${version[0]}` };
    if (uuidFromBytes(bytes, 1) !== userId) return { hasError: true, message: 'invalid user' };

    const optLength = bytes[17];
    const commandIndex = 18 + optLength;
    if (commandIndex >= length) return { hasError: true, message: 'truncated header' };
    const command = bytes[commandIndex];
    if (command !== 1) {
        return { hasError: true, message: `command ${command} is not supported` };
    }

    const portIndex = commandIndex + 1;
    if (portIndex + 2 > length) return { hasError: true, message: 'truncated header' };
    const portRemote = (bytes[portIndex] << 8) | bytes[portIndex + 1];
    if (portRemote === 0) return { hasError: true, message: 'invalid port' };

    const addressTypeIndex = portIndex + 2;
    if (addressTypeIndex >= length) return { hasError: true, message: 'truncated header' };
    const addressType = bytes[addressTypeIndex];
    let addressValueIndex = addressTypeIndex + 1;
    let addressLength = 0;
    let addressRemote = '';

    switch (addressType) {
        case 1:
            addressLength = 4;
            if (addressValueIndex + addressLength > length) {
                return { hasError: true, message: 'truncated address' };
            }
            addressRemote = bytes.slice(addressValueIndex, addressValueIndex + 4).join('.');
            break;
        case 2: {
            if (addressValueIndex >= length) return { hasError: true, message: 'truncated address' };
            addressLength = bytes[addressValueIndex];
            addressValueIndex += 1;
            if (addressLength === 0 || addressValueIndex + addressLength > length) {
                return { hasError: true, message: 'truncated address' };
            }
            try {
                addressRemote = new TextDecoder('utf-8', { fatal: true })
                    .decode(buffer.slice(addressValueIndex, addressValueIndex + addressLength));
            } catch {
                return { hasError: true, message: 'invalid address' };
            }
            break;
        }
        case 3: {
            addressLength = 16;
            if (addressValueIndex + addressLength > length) {
                return { hasError: true, message: 'truncated address' };
            }
            const parts = [];
            for (let i = 0; i < 8; i++) {
                const offset = addressValueIndex + i * 2;
                parts.push(((bytes[offset] << 8) | bytes[offset + 1]).toString(16));
            }
            addressRemote = parts.join(':');
            break;
        }
        default:
            return { hasError: true, message: `invalid address type ${addressType}` };
    }

    if (!addressRemote) return { hasError: true, message: 'empty address' };

    return {
        hasError: false,
        addressRemote,
        portRemote,
        rawDataIndex: addressValueIndex + addressLength,
        version,
    };
}

const byteToHex = Array.from({ length: 256 }, (_, i) => (i + 256).toString(16).slice(1));

function uuidFromBytes(arr, offset) {
    const h = (i) => byteToHex[arr[offset + i]];
    return (
        h(0) + h(1) + h(2) + h(3) + '-' + h(4) + h(5) + '-' + h(6) + h(7) + '-' +
        h(8) + h(9) + '-' + h(10) + h(11) + h(12) + h(13) + h(14) + h(15)
    );
}

// Owns the remote side of one WebSocket: the current TCP socket, its one
// persistent writer, and the order bytes reach it.
//
// All remote writes go through a promise chain, so the first payload, held
// bytes, a retry's replay and later payload frames can never overtake each
// other or contend for the writer lock (a second getWriter() on a locked
// writable throws, which is how separate early-data/payload frames used to
// kill the connection).
//
// Cloudflare-hosted targets refuse direct connections from Workers, so a
// direct connection that fails — synchronously, on the first write, or by
// closing before any byte comes back — is retried once through one of the
// user's own proxy IPs, replaying the first payload and any held bytes.
// The retry only happens while the whole client stream is still replayable:
// once bytes beyond the first payload have been flushed to the direct
// socket, or any byte has come back, there is no retry. With no proxy IPs
// configured there is nothing to retry through — the connection fails
// instead of routing through a hardcoded third-party host.
function makeOutbound(webSocket, settings) {
    let socket = null;
    let writer = null;
    let chain = Promise.resolve();
    let headerInfo = null;
    let rawClientData = null;
    let responseHeader = null;
    let hasIncomingData = false;
    let confirmed = false; // direct path proved itself, or bytes committed to it
    let extraFlushed = false; // bytes past the first payload reached the direct socket
    let retryStarted = false;
    let retrySettled = null;
    let closed = false;
    let pending = [];
    let pendingBytes = 0;
    let pendingTimer = null;

    // Runs tasks one at a time, in enqueue order, even if an earlier task
    // rejected. The returned promise carries the task's own result.
    function enqueue(task) {
        const result = chain.then(task, task);
        chain = result;
        result.catch(() => { });
        return result;
    }

    function closeAll() {
        closed = true;
        pending = [];
        pendingBytes = 0;
        safeCloseTcpSocket(socket);
        safeCloseWebSocket(webSocket);
    }

    function failWebSocket(reason) {
        closed = true;
        pending = [];
        pendingBytes = 0;
        safeCloseTcpSocket(socket);
        try {
            // Close reasons are capped at 123 bytes; keep well under it.
            webSocket.close(1011, String(reason).slice(0, 100));
        } catch {
            safeCloseWebSocket(webSocket);
        }
    }

    function connectSocket(address, port) {
        if (address.includes(':') && !address.startsWith('[')) address = `[${address}]`;
        const tcpSocket = connect({ hostname: address, port });
        const oldSocket = socket;
        const oldWriter = writer;
        socket = tcpSocket;
        writer = tcpSocket.writable.getWriter();
        if (oldSocket && oldSocket !== tcpSocket) {
            try {
                if (oldWriter) oldWriter.releaseLock();
            } catch { }
            safeCloseTcpSocket(oldSocket);
        }
        pipeRemoteToWS(tcpSocket);
        return tcpSocket;
    }

    // Writes the held bytes to the current socket. Only called from inside
    // a chain task (or the retry, which is one), so ordering is preserved.
    async function flushPending() {
        const chunks = pending;
        pending = [];
        pendingBytes = 0;
        for (const chunk of chunks) await writer.write(chunk);
    }

    function confirmDirect() {
        if (confirmed) return;
        confirmed = true;
        if (!pending.length) return;
        extraFlushed = true;
        enqueue(async () => {
            try {
                await flushPending();
            } catch {
                closeAll();
            }
        });
    }

    let retrySettledResolve = null;
    function markRetryStarted() {
        retryStarted = true;
        retrySettled = new Promise((resolve) => {
            retrySettledResolve = resolve;
        });
    }

    // The one retry, run as a chain task so held/queued bytes keep their
    // order around the replay. Throws after closing the WebSocket when the
    // retry cannot be made or fails.
    async function performRetry() {
        try {
            if (closed) return;
            if (hasIncomingData) return; // direct path answered; nothing to retry
            if (extraFlushed) {
                // Bytes past the first payload already reached the direct
                // socket and cannot be replayed whole; fail honestly
                // instead of restarting a truncated stream.
                closeAll();
                return;
            }
            if (!settings.pips.length) {
                failWebSocket('Direct connection failed and no proxy IP is configured');
                throw new Error('no proxy IP configured');
            }
            const endpoint = settings.pips[Math.floor(Math.random() * settings.pips.length)];
            const { host, port } = parseHostPort(endpoint);
            try {
                const tcpSocket = connectSocket(host, port);
                tcpSocket.closed.catch(() => { }).finally(() => {
                    if (tcpSocket === socket) safeCloseWebSocket(webSocket);
                });
                await writer.write(rawClientData);
                confirmed = true;
                await flushPending();
            } catch (error) {
                failWebSocket(`Retry failed: ${error && error.message || error}`);
                throw error;
            }
        } finally {
            if (retrySettledResolve) retrySettledResolve();
        }
    }

    function enqueueRetry() {
        if (closed || hasIncomingData || retryStarted) return;
        markRetryStarted();
        enqueue(performRetry);
    }

    async function pipeRemoteToWS(tcpSocket) {
        let incoming = false;
        try {
            await tcpSocket.readable.pipeTo(new WritableStream({
                async write(chunk) {
                    if (tcpSocket !== socket || closed) return; // superseded by the retry
                    incoming = true;
                    hasIncomingData = true;
                    confirmDirect();
                    if (webSocket.readyState !== WS_READY_STATE_OPEN) {
                        throw new Error('WebSocket is not open');
                    }
                    if (responseHeader) {
                        const header = responseHeader;
                        responseHeader = null;
                        webSocket.send(await new Blob([header, chunk]).arrayBuffer());
                    } else {
                        webSocket.send(chunk);
                    }
                },
                abort() {
                    if (tcpSocket === socket) safeCloseTcpSocket(tcpSocket);
                },
            }));
        } catch {
            if (tcpSocket !== socket || closed) return;
            if (incoming) {
                closeAll();
                return;
            }
            // No byte ever came back: fall through to the retry instead of
            // closing the WebSocket the retry still needs.
        }
        if (tcpSocket !== socket || closed || incoming) return;
        enqueueRetry();
    }

    return {
        // Parses are done by the caller; this connects direct and sends the
        // first payload, retrying through a proxy IP when that fails before
        // anything came back. Resolves once the first payload is on its way
        // (direct or via the retry), rejects when the connection is dead.
        async start(header, rawData) {
            headerInfo = header;
            rawClientData = rawData;
            responseHeader = new Uint8Array([header.version[0], 0]);
            await enqueue(async () => {
                try {
                    connectSocket(headerInfo.addressRemote, headerInfo.portRemote);
                    await writer.write(rawClientData);
                } catch (error) {
                    if (hasIncomingData) {
                        closeAll();
                        throw error;
                    }
                    if (retryStarted) return; // queued retry task takes over
                    markRetryStarted();
                    await performRetry();
                }
            });
        },

        // A payload frame after the header frame.
        async write(chunk) {
            if (!(chunk instanceof ArrayBuffer) && !ArrayBuffer.isView(chunk)) {
                throw new Error('invalid data');
            }
            if (closed) throw new Error('connection closed');
            if (!confirmed) {
                pending.push(chunk);
                pendingBytes += chunk.byteLength;
                if (!pendingTimer) {
                    pendingTimer = setTimeout(() => {
                        if (closed || confirmed || retryStarted || !pending.length) return;
                        confirmed = true;
                        extraFlushed = true;
                        enqueue(async () => {
                            try {
                                await flushPending();
                            } catch {
                                closeAll();
                            }
                        });
                    }, PENDING_HOLD_MS);
                }
                if (pendingBytes <= MAX_PENDING_BYTES) return;
                if (retryStarted) {
                    // Held bytes are about to be replayed (or the connection
                    // is about to fail); wait for that instead of flushing
                    // them to the dying direct socket. Awaiting here is the
                    // backpressure that bounds the hold.
                    await retrySettled;
                    if (closed) throw new Error('connection closed');
                    return;
                }
                // Hold cap reached: commit to the direct connection.
                confirmed = true;
                extraFlushed = true;
                await enqueue(async () => {
                    try {
                        await flushPending();
                    } catch (error) {
                        closeAll();
                        throw error;
                    }
                });
                return;
            }
            await enqueue(async () => {
                if (closed || !writer) throw new Error('connection closed');
                try {
                    await writer.write(chunk);
                } catch (error) {
                    closeAll();
                    throw error;
                }
            });
        },

        close() {
            closeAll();
        },
    };
}

function makeReadableWebSocketStream(webSocket, earlyDataHeader) {
    let cancelled = false;
    return new ReadableStream({
        start(controller) {
            webSocket.addEventListener('message', (event) => {
                if (!cancelled) controller.enqueue(event.data);
            });
            webSocket.addEventListener('close', () => {
                safeCloseWebSocket(webSocket);
                if (!cancelled) controller.close();
            });
            webSocket.addEventListener('error', (err) => controller.error(err));

            const { earlyData, error } = base64ToArrayBuffer(earlyDataHeader);
            if (error) controller.error(error);
            else if (earlyData) controller.enqueue(earlyData);
        },
        cancel() {
            if (cancelled) return;
            cancelled = true;
            safeCloseWebSocket(webSocket);
        },
    });
}

// Early data is base64url (padding optional, as Xray sends it unpadded).
// Length and charset are validated before decoding so a hostile or broken
// header cannot make the Worker decode an unbounded or non-base64 string.
function base64ToArrayBuffer(base64Str) {
    if (!base64Str) return { earlyData: null, error: null };
    if (base64Str.length > MAX_EARLY_DATA_CHARS || !/^[A-Za-z0-9_-]+={0,2}$/.test(base64Str)) {
        return { earlyData: null, error: new Error('invalid early data') };
    }
    const core = base64Str.replace(/=+$/, '');
    if (core.length % 4 === 1 || (core.length !== base64Str.length && base64Str.length % 4 !== 0)) {
        return { earlyData: null, error: new Error('invalid early data') };
    }
    try {
        const padded = core.replace(/-/g, '+').replace(/_/g, '/')
            .padEnd(Math.ceil(core.length / 4) * 4, '=');
        const decoded = atob(padded);
        return { earlyData: Uint8Array.from(decoded, (c) => c.charCodeAt(0)).buffer, error: null };
    } catch (error) {
        return { earlyData: null, error };
    }
}

function safeCloseTcpSocket(socket) {
    try {
        if (socket) socket.close();
    } catch { }
}

function safeCloseWebSocket(socket) {
    try {
        if (socket.readyState === WS_READY_STATE_OPEN || socket.readyState === WS_READY_STATE_CLOSING) socket.close();
    } catch { }
}

function parseHostPort(input) {
    const match = String(input).trim().match(/^(?:\[(?<ipv6>.+?)\]|(?<host>[^:]+))(?::(?<port>\d+))?$/);
    if (!match) throw new Error(`Invalid host:port: ${input}`);
    const { ipv6, host, port } = match.groups;
    return {
        host: ipv6 ? `[${ipv6}]` : host,
        port: port ? Number(port) : 443
    };
}
