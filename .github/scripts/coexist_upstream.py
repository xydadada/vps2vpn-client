"""A plain HTTP proxy (CONNECT and absolute-URI requests) on loopback that
logs each target, so a test can tell traffic went through it.

Usage: python -I coexist_upstream.py <log file> <port>
"""

import asyncio
import sys
from urllib.parse import urlsplit

LOG, PORT = sys.argv[1], int(sys.argv[2])
ANDROID_CHECK = sys.argv[3:] == ['--android-check']


async def android_response(reader, writer, method, target):
    if method == 'CONNECT' and target == '192.0.2.1:18081':
        writer.write(b'HTTP/1.1 200 Connection established\r\n\r\n')
        await writer.drain()
        request = await asyncio.wait_for(reader.readuntil(b'\r\n\r\n'), 10)
        line = request.split(b'\r\n', 1)[0].decode('latin-1')
    elif method == 'GET' and urlsplit(target).netloc == '192.0.2.1:18081':
        line = f'GET {urlsplit(target).path} HTTP/1.1'
    else:
        return False
    if line == 'GET /android-check HTTP/1.1':
        with open(LOG, 'a', encoding='utf-8') as log:
            log.write('GET /android-check\n')
        writer.write(b'HTTP/1.1 204 No Content\r\nX-Check: android-upstream\r\nConnection: close\r\n\r\n')
        await writer.drain()
    writer.close()
    return True


async def pipe(reader, writer):
    try:
        while data := await reader.read(65536):
            writer.write(data)
            await writer.drain()
    except (ConnectionError, OSError):
        pass
    finally:
        writer.close()


async def handle(reader, writer):
    try:
        method, target, _ = (await reader.readline()).decode('latin-1').split(' ', 2)
        headers = []
        while (line := await reader.readline()) not in (b'\r\n', b'\n', b''):
            headers.append(line)
        if ANDROID_CHECK and await android_response(reader, writer, method, target):
            return
        if method == 'CONNECT':
            host, port = target.rsplit(':', 1)
            up_reader, up_writer = await asyncio.open_connection(host.strip('[]'), int(port))
            writer.write(b'HTTP/1.1 200 Connection established\r\n\r\n')
            await writer.drain()
        else:
            url = urlsplit(target)
            host, port = url.hostname, url.port or 80
            up_reader, up_writer = await asyncio.open_connection(host, port)
            path = (url.path or '/') + (f'?{url.query}' if url.query else '')
            kept = [h for h in headers if not h.lower().startswith(b'proxy-')]
            up_writer.write(f'{method} {path} HTTP/1.1\r\n'.encode() + b''.join(kept) + b'\r\n')
        with open(LOG, 'a', encoding='utf-8') as log:
            log.write(f'{method} {host}:{port}\n')
        await asyncio.gather(pipe(reader, up_writer), pipe(up_reader, writer))
    except (ConnectionError, OSError, ValueError, asyncio.IncompleteReadError, asyncio.LimitOverrunError):
        writer.close()


async def main():
    server = await asyncio.start_server(handle, '127.0.0.1', PORT)
    async with server:
        await server.serve_forever()


if __name__ == '__main__':
    asyncio.run(main())
