import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { pathToFileURL } from 'node:url';
import { spawnProxy } from './proxy-launch.mjs';

function encode(msg) {
  const body = Buffer.from(JSON.stringify(msg), 'utf8');
  return Buffer.concat([Buffer.from(`Content-Length: ${body.length}\r\n\r\n`, 'ascii'), body]);
}

function createFakeTinymist(dir) {
  const script = path.join(dir, 'fake-tinymist.mjs');
  const logFile = path.join(dir, 'tinymist-seen.jsonl');
  fs.writeFileSync(script, `#!/usr/bin/env node
import fs from 'node:fs';
const logFile = ${JSON.stringify(logFile)};
let buf = Buffer.alloc(0);
function send(msg) {
  const body = Buffer.from(JSON.stringify(msg), 'utf8');
  process.stdout.write(Buffer.concat([Buffer.from(\`Content-Length: \${body.length}\\r\\n\\r\\n\`, 'ascii'), body]));
}
process.stdin.on('data', (chunk) => {
  buf = Buffer.concat([buf, chunk]);
  while (true) {
    const end = buf.indexOf('\\r\\n\\r\\n');
    if (end === -1) break;
    const match = buf.subarray(0, end).toString('ascii').match(/Content-Length:\\s*(\\d+)/i);
    if (!match) { buf = buf.subarray(end + 4); continue; }
    const len = parseInt(match[1], 10);
    if (buf.length < end + 4 + len) break;
    const msg = JSON.parse(buf.subarray(end + 4, end + 4 + len).toString('utf8'));
    buf = buf.subarray(end + 4 + len);
    fs.appendFileSync(logFile, JSON.stringify(msg) + '\\n');
    if (msg.method === 'initialize') {
      send({ jsonrpc: '2.0', id: msg.id, result: { capabilities: {} } });
    } else if (msg.id !== undefined) {
      send({ jsonrpc: '2.0', id: msg.id, result: msg.method === 'textDocument/documentHighlight' ? [] : null });
    }
  }
});
process.stdin.on('end', () => process.exit(0));
`, { mode: 0o755 });
  return { script, logFile };
}

test('Typst mode switches preview on tab activity, falls back on close, and exits on stdin EOF', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'typst-multifile-'));
  try {
    const { script, logFile } = createFakeTinymist(dir);
    const fileA = path.join(dir, 'a.typ');
    const fileB = path.join(dir, 'b.typ');
    const uriA = pathToFileURL(fileA).href;
    const uriB = pathToFileURL(fileB).href;

    const child = spawnProxy(script, false);
    const replies = [];
    let buf = Buffer.alloc(0);
    child.stdout.on('data', (chunk) => {
      buf = Buffer.concat([buf, chunk]);
      while (true) {
        const end = buf.indexOf('\r\n\r\n');
        if (end === -1) break;
        const match = buf.subarray(0, end).toString('ascii').match(/Content-Length:\s*(\d+)/i);
        const len = parseInt(match[1], 10);
        if (buf.length < end + 4 + len) break;
        replies.push(JSON.parse(buf.subarray(end + 4, end + 4 + len).toString('utf8')));
        buf = buf.subarray(end + 4 + len);
      }
    });

    const waitFor = (pred, ms = 3000) => new Promise((resolve, reject) => {
      const start = Date.now();
      const tick = () => {
        if (pred()) return resolve();
        if (Date.now() - start > ms) return reject(new Error('timeout waiting for condition'));
        setTimeout(tick, 20);
      };
      tick();
    });

    child.stdin.write(encode({
      jsonrpc: '2.0', id: 1, method: 'initialize',
      params: { initializationOptions: { previewProxy: { openBrowser: false } } }
    }));
    await waitFor(() => replies.some((r) => r.id === 1));

    child.stdin.write(encode({ jsonrpc: '2.0', method: 'initialized', params: {} }));
    child.stdin.write(encode({ jsonrpc: '2.0', method: 'textDocument/didOpen', params: { textDocument: { uri: uriA, languageId: 'typst', version: 1, text: '= A\n' } } }));
    child.stdin.write(encode({ jsonrpc: '2.0', method: 'textDocument/didOpen', params: { textDocument: { uri: uriB, languageId: 'typst', version: 1, text: '= B\n' } } }));
    child.stdin.write(encode({ jsonrpc: '2.0', id: 2, method: 'textDocument/documentHighlight', params: { textDocument: { uri: uriA }, position: { line: 0, character: 1 } } }));
    await waitFor(() => replies.some((r) => r.id === 2));

    child.stdin.write(encode({ jsonrpc: '2.0', method: 'textDocument/didClose', params: { textDocument: { uri: uriA } } }));
    child.stdin.write(encode({ jsonrpc: '2.0', id: 3, method: 'workspace/executeCommand', params: { command: 'typst-preview.syncCursor' } }));
    await waitFor(() => replies.some((r) => r.id === 3));

    const exited = new Promise((resolve) => child.once('exit', (code, signal) => resolve({ code, signal })));
    child.stdin.end();
    const exitInfo = await Promise.race([
      exited,
      new Promise((_, reject) => setTimeout(() => { child.kill('SIGKILL'); reject(new Error('proxy did not exit on stdin EOF')); }, 3000))
    ]);
    assert.equal(exitInfo.code, 0);

    const seen = fs.readFileSync(logFile, 'utf8').trim().split('\n').map((line) => JSON.parse(line));
    const focused = seen
      .filter((m) => m.method === 'workspace/executeCommand' && m.params?.command === 'tinymist.focusMain')
      .map((m) => m.params.arguments[0]);
    assert.deepEqual(focused, [fileA, fileB, fileA, fileB]);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('Markdown mode switches preview on tab activity and falls back on close', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'md-multifile-'));
  try {
    const { script, logFile } = createFakeTinymist(dir);
    const fileA = path.join(dir, 'a.md');
    const fileB = path.join(dir, 'b.md');
    const uriA = pathToFileURL(fileA).href;
    const uriB = pathToFileURL(fileB).href;

    const child = spawnProxy(script, true);
    const replies = [];
    let buf = Buffer.alloc(0);
    child.stdout.on('data', (chunk) => {
      buf = Buffer.concat([buf, chunk]);
      while (true) {
        const end = buf.indexOf('\r\n\r\n');
        if (end === -1) break;
        const match = buf.subarray(0, end).toString('ascii').match(/Content-Length:\s*(\d+)/i);
        const len = parseInt(match[1], 10);
        if (buf.length < end + 4 + len) break;
        replies.push(JSON.parse(buf.subarray(end + 4, end + 4 + len).toString('utf8')));
        buf = buf.subarray(end + 4 + len);
      }
    });

    const waitFor = (pred, ms = 3000) => new Promise((resolve, reject) => {
      const start = Date.now();
      const tick = () => {
        if (pred()) return resolve();
        if (Date.now() - start > ms) return reject(new Error('timeout waiting for condition'));
        setTimeout(tick, 20);
      };
      tick();
    });

    child.stdin.write(encode({
      jsonrpc: '2.0', id: 1, method: 'initialize',
      params: { initializationOptions: { previewProxy: { openBrowser: false } } }
    }));
    await waitFor(() => replies.some((r) => r.id === 1));

    child.stdin.write(encode({ jsonrpc: '2.0', method: 'initialized', params: {} }));
    child.stdin.write(encode({ jsonrpc: '2.0', method: 'textDocument/didOpen', params: { textDocument: { uri: uriA, languageId: 'markdown', version: 1, text: '# A\n' } } }));
    child.stdin.write(encode({ jsonrpc: '2.0', method: 'textDocument/didOpen', params: { textDocument: { uri: uriB, languageId: 'markdown', version: 1, text: '# B\n' } } }));
    child.stdin.write(encode({ jsonrpc: '2.0', id: 2, method: 'textDocument/didSave', params: { textDocument: { uri: uriA } } }));
    child.stdin.write(encode({ jsonrpc: '2.0', id: 3, method: 'textDocument/documentHighlight', params: { textDocument: { uri: uriA }, position: { line: 0, character: 1 } } }));
    await waitFor(() => replies.some((r) => r.id === 3));

    child.stdin.write(encode({ jsonrpc: '2.0', method: 'textDocument/didClose', params: { textDocument: { uri: uriA } } }));
    child.stdin.write(encode({ jsonrpc: '2.0', id: 4, method: 'textDocument/documentHighlight', params: { textDocument: { uri: uriB }, position: { line: 0, character: 1 } } }));
    await waitFor(() => replies.some((r) => r.id === 4));

    const exited = new Promise((resolve) => child.once('exit', (code, signal) => resolve({ code, signal })));
    child.stdin.end();
    const exitInfo = await Promise.race([
      exited,
      new Promise((_, reject) => setTimeout(() => { child.kill('SIGKILL'); reject(new Error('proxy did not exit on stdin EOF')); }, 3000))
    ]);
    assert.equal(exitInfo.code, 0);

    const seen = fs.readFileSync(logFile, 'utf8').trim().split('\n').map((line) => JSON.parse(line));
    const focused = seen
      .filter((m) => m.method === 'workspace/executeCommand' && m.params?.command === 'tinymist.focusMain')
      .map((m) => m.params.arguments[0]);
    assert.deepEqual(focused, [
      `${fileA}.zed-preview.typ`,
      `${fileB}.zed-preview.typ`,
      `${fileA}.zed-preview.typ`,
      `${fileB}.zed-preview.typ`
    ]);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
