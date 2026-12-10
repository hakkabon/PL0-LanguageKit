#!/usr/bin/env python3
"""Exercise the real stdio server; no editor extension or Python package needed."""
import json
import os
from pathlib import Path
import selectors
import subprocess
import sys
import time


class Client:
    def __init__(self, binary):
        self.process = subprocess.Popen([str(binary), '--stdio'], stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.buffer = b''
        self.selector = selectors.DefaultSelector()
        self.selector.register(self.process.stdout, selectors.EVENT_READ)

    def send(self, method, params=None, request=None, fragmented=False):
        value = dict(jsonrpc='2.0', method=method, params=params or {})
        if request is not None:
            value['id'] = request
        body = json.dumps(value, ensure_ascii=False).encode('utf-8')
        frame = f'Content-Length: {len(body)}\r\n\r\n'.encode() + body
        chunks = [frame[:7], frame[7:23], frame[23:]] if fragmented else [frame]
        for chunk in chunks:
            self.process.stdin.write(chunk)
            self.process.stdin.flush()

    def read(self):
        deadline = time.monotonic() + 10
        while True:
            if b'\r\n\r\n' in self.buffer:
                header, body = self.buffer.split(b'\r\n\r\n', 1)
                count = int(header.split(b':', 1)[1].strip())
                if len(body) >= count:
                    result = json.loads(body[:count])
                    self.buffer = body[count:]
                    return result
            if not self.selector.select(max(0, deadline - time.monotonic())):
                raise AssertionError('Timed out waiting for an interactive LSP response')
            chunk = os.read(self.process.stdout.fileno(), 4096)
            if not chunk:
                raise AssertionError('Server closed stdout unexpectedly')
            self.buffer += chunk

    def finish(self):
        self.send('shutdown', request=99)
        assert self.read()['result'] is None
        self.send('exit')
        self.process.stdin.close()
        assert self.process.wait(timeout=10) == 0
        assert not self.buffer
        assert self.process.stdout.read() == b''
        assert self.process.stderr.read() == b''
        self.selector.close()


def main(binary):
    client = Client(binary)
    try:
        capabilities = dict(workspace=dict(workspaceEdit=dict(documentChanges=True)),
            textDocument=dict(codeAction=dict(codeActionLiteralSupport=dict(codeActionKind=dict(valueSet=['quickfix'])))))
        client.send('initialize', dict(capabilities=capabilities), request=1, fragmented=True)
        caps = client.read()['result']['capabilities']
        assert caps['definitionProvider'] and caps['referencesProvider']
        assert caps['renameProvider']['prepareProvider']
        assert caps['completionProvider'] and caps['hoverProvider']
        assert caps['semanticTokensProvider']['full'] is True
        uri = 'untitled:pl0-smoke'
        source = 'var x; begin x := 1 end'
        client.send('textDocument/didOpen', dict(textDocument=dict(uri=uri, languageId='pl0', version=1, text=source)))
        published = client.read()['params']
        assert published['diagnostics']
        point = lambda n: dict(line=0, character=n)
        client.send('textDocument/codeAction', dict(textDocument=dict(uri=uri),
            range=dict(start=point(0), end=point(len(source))), context=dict(diagnostics=published['diagnostics'])), request=2)
        actions = client.read()['result']
        change = next(a['edit']['documentChanges'][0] for a in actions if a['edit']['documentChanges'][0]['edits'][0]['newText'] == '.')
        assert change['textDocument']['version'] == 1
        client.send('textDocument/didChange', dict(textDocument=dict(uri=uri, version=2), contentChanges=[dict(range=e['range'], text=e['newText']) for e in change['edits']]))
        assert client.read()['params']['diagnostics'] == []
        client.send('textDocument/completion', dict(textDocument=dict(uri=uri), position=point(4)), request=20)
        assert any(item['label'] == 'x' for item in client.read()['result']['items'])
        client.send('textDocument/hover', dict(textDocument=dict(uri=uri), position=point(source.rindex('x'))), request=21)
        hovered = client.read()['result']
        assert hovered['contents']['kind'] == 'plaintext'
        assert hovered['range']['start']['character'] == source.rindex('x')
        client.send('textDocument/semanticTokens/full', dict(textDocument=dict(uri=uri)), request=22)
        assert client.read()['result']['data']
        client.send('$/cancelRequest', dict(id='unknown'))
        client.send('textDocument/definition', dict(textDocument=dict(uri=uri), position=point(source.rindex('x'))), request=3)
        assert client.read()['result'] == dict(uri=uri, range=dict(start=point(4), end=point(5)))
        client.send('textDocument/references', dict(textDocument=dict(uri=uri), position=point(4), context=dict(includeDeclaration=False)), request=4)
        assert len(client.read()['result']) == 1
        client.send('textDocument/rename', dict(textDocument=dict(uri=uri), position=point(4), newName='counter'), request=5)
        change = client.read()['result']['documentChanges'][0]
        assert change['textDocument'] == dict(uri=uri, version=2) and len(change['edits']) == 2
        edits = sorted(change['edits'], key=lambda e: e['range']['start']['character'], reverse=True)
        client.send('textDocument/didChange', dict(textDocument=dict(uri=uri, version=3), contentChanges=[dict(range=e['range'], text=e['newText']) for e in edits]))
        assert client.read()['params']['diagnostics'] == []
        client.send('textDocument/prepareRename', dict(textDocument=dict(uri=uri), position=point(4)), request=6)
        assert client.read()['result']['placeholder'] == 'counter'
        client.send('textDocument/rename', dict(textDocument=dict(uri=uri), position=point(4), newName='begin'), request=7)
        assert client.read()['error']['code'] == -32803
        client.finish()
    finally:
        if client.process.poll() is None:
            client.process.kill()
            client.process.wait()
    print('Passed PL/0 stdio: recovery, definitions, references, applied rename and shutdown')


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit('Usage: python3 scripts/lsp-smoke.py /absolute/path/to/pl0-language-server')
    main(Path(sys.argv[1]).resolve())
