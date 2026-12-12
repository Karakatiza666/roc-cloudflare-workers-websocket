// examples/client.roc: a Worker that connects out to a WebSocket server of Node (the `ws` package of Miniflare).
// The server: "info" gives the protocol it picked and the header x-test, "delay <ms> <text>" gives the text after <ms>,
// "close me" closes with 4005 "peer bye", other text comes back as "echo <text>", bytes come back. It refuses the
// path /no (403). A second server has a self-signed certificate (TLS, made with openssl).
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { createServer } from 'node:https';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { eq, ok, sleep } from './lib.mjs';

let wss = null, server = '';
const serverCloses = [];
let connections = 0;
// A TLS server with a self-signed certificate (made with openssl), for what the runtime says about it.
let certDir = '', tlsServer = null, tlsWss = null, tlsUrl = '', tlsConnections = 0;
export async function setup(t) {
  const { WebSocketServer } = t.wsPackage();
  wss = new WebSocketServer({ port: 0, host: '127.0.0.1', verifyClient: (info) => info.req.url !== '/no' });
  wss.on('connection', () => connections++);
  wss.on('connection', (ws) => ws.on('close', (code, reason) => serverCloses.push(`${code} ${reason}`)));
  wss.on('connection', (ws, req) => ws.on('message', (m, binary) => {
    if (binary) return ws.send(m);
    const text = m.toString();
    const d = /^delay (\d+) (.*)$/.exec(text);
    if (text === 'info') ws.send(`proto=${ws.protocol} x-test=${req.headers['x-test']}`);
    else if (text === 'close me') ws.close(4005, 'peer bye');
    else if (d) setTimeout(() => ws.send(d[2]), Number(d[1]));
    else ws.send(`echo ${text}`);
  }));
  await new Promise((r) => wss.once('listening', r));
  server = `ws://127.0.0.1:${wss.address().port}`;
  const dir = certDir = mkdtempSync(join(process.env.TMPDIR ?? tmpdir(), 'tls-'));
  execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '2', '-subj', '/CN=127.0.0.1', '-addext', 'subjectAltName=IP:127.0.0.1', '-keyout', join(dir, 'key.pem'), '-out', join(dir, 'cert.pem')], { stdio: 'ignore' });
  tlsServer = createServer({ key: readFileSync(join(dir, 'key.pem')), cert: readFileSync(join(dir, 'cert.pem')) });
  tlsWss = new WebSocketServer({ server: tlsServer });
  tlsWss.on('connection', () => tlsConnections++);
  await new Promise((r) => tlsServer.listen(0, '127.0.0.1', r));
  tlsUrl = `ws://127.0.0.1:${tlsServer.address().port}`;
}
export async function teardown() {
  wss?.close();
  tlsWss?.close();
  tlsServer?.close();
  if (certDir) rmSync(certDir, { recursive: true, force: true });
}
const get = async (t, path, extra = '') => (await fetch(`${t.url}${path}?url=${encodeURIComponent(server)}${extra}`)).text();

const closure = (code, reason, by = 'Us', clean = 'True') => `{ by: ${by}, clean: ${clean}, code: ${code}, reason: "${reason}" }`;

export const checks = [
  ['Connect: subprotocol, header, extensions; send!, receive!, receive_within!; Closing before the peer answers', async (t) => {
    eq(await get(t, 'talk'), [
      'protocol=chat extensions=Reported([])',
      'info=Text("proto=chat x-test=yes")',
      'bytes=Binary([0, 1, 255])',
      'first=TimedOut',
      'second=Message(Text("late"))',
      'sent=Err(Closing)',
      'again=Err(Closing)',
      `final=Err(Closed(${closure(1000, 'done')}))`,
    ].join(' '), 'the answer');
  }],
  ['a message each way, then close_and_wait! at once, 30 times: every close is clean', async (t) => {
    eq(await get(t, 'exchange', '&n=30'), 'clean=30 other=[]', 'the closures');
  }],
  ['the peer closes: the same closure from receive!, send! and close!', async (t) => {
    const c = `Err(Closed(${closure(4005, 'peer bye', 'Peer')}))`;
    eq(await get(t, 'peer_close'), `got=${c} sent=${c} close=${c}`, 'the answer');
  }],
  ['a stale connection value: close! and send! give the closure the runtime has', async (t) => {
    const c = closure(4001, 'generic');
    eq(await get(t, 'stale'), `closure=${c} close=Err(Closed(${c})) send=Err(Closed(${c}))`, 'the answer');
  }],
  ['errors: max_message, a refused upgrade, close codes and reasons that may not be sent', async (t) => {
    eq(await get(t, 'errors'), [
      `limit small=Text("echo hi") large=Err(Closed(${closure(1009, 'a message of more than 10 bytes', 'Us', 'False')}))`,
      'refused=Err(Refused("the server did not answer the upgrade with 101"))',
      'bad=Err(InvalidClose("the close code 1005 may not be sent"))',
      'long=Err(InvalidClose("a close reason of 124 bytes; at most 123"))',
      'still=Ok(Text("echo still"))',
    ].join(' '), 'the answer');
    for (let i = 0; i < 60 && !serverCloses.includes('1009 a message of more than 10 bytes'); i++) await sleep(50);
    ok(serverCloses.includes('1009 a message of more than 10 bytes'), `the server got Close 1009: ${JSON.stringify(serverCloses)}`);
  }],
  ['tls: a trust other than Default on wss:// and https:// is Unsupported before fetch; ws:// ignores tls; Default goes to the runtime', async (t) => {
    const before = connections;
    const out = await get(t, 'tls');
    const unsupported = 'Err(Unsupported("a Worker\'s fetch uses the runtime\'s certificate roots; tls.trust must be Default"))';
    const [first, def, none] = out.split('\n');
    eq(first, `add_pem=${unsupported} danger=${unsupported} https_pem=${unsupported} upper=${unsupported} plain=Ok(Text("echo tls"))`, 'the answer');
    ok(def.startsWith('default=Err(') && !def.includes('Unsupported'), `Default goes to fetch and fails there: ${def}`);
    ok(none.startsWith('none=Err(') && !none.includes('Unsupported'), `no tls goes to fetch and fails there: ${none}`);
    ok(!def.includes('TlsFailed') && !none.includes('TlsFailed'), 'the adapter makes up no TlsFailed');
    // Only the plain connection of the check reached the server.
    eq(connections - before, 1, 'connections at the server');
    return def.replace(/reference = \w+/, 'reference = ...');
  }],
  ['tls: a server with a self-signed certificate, Default trust: the runtime fails the connect, no TlsFailed, no WebSocket at the server', async (t) => {
    const out = await (await fetch(`${t.url}tls_default?url=${encodeURIComponent(tlsUrl)}`)).text();
    ok(out.startsWith('default=Err(SocketErr('), `the runtime's failure as SocketErr: ${out}`);
    ok(!out.includes('TlsFailed') && !out.includes('Unsupported'), out);
    eq(tlsConnections, 0, 'WebSocket connections at the TLS server');
    return out.replace(/reference = \w+/, 'reference = ...');
  }],
];
