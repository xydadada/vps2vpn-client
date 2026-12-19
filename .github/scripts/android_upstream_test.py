import asyncio
import runpy
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch


class AndroidUpstreamTest(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.log = Path(tmp.name) / 'requests.log'
        script = Path(__file__).with_name('coexist_upstream.py')
        with patch.object(sys, 'argv', [str(script), str(self.log), '0', '--android-check']):
            self.handler = runpy.run_path(str(script))['handle']
        server = await asyncio.start_server(self.handler, '127.0.0.1', 0)
        self.addAsyncCleanup(server.wait_closed)
        self.addCleanup(server.close)
        self.address = server.sockets[0].getsockname()

    async def test_round_trip_requires_a_complete_request_inside_connect(self):
        reader, writer = await asyncio.open_connection(*self.address)
        self.addCleanup(writer.close)
        writer.write(b'CONNECT 192.0.2.1:18081 HTTP/1.1\r\n\r\n')
        self.assertIn(b'200 ', await asyncio.wait_for(reader.readuntil(b'\r\n\r\n'), 3))
        self.assertFalse(self.log.exists())
        writer.write(b'GET /android-check HTTP/1.1\r\nHost: 192.0.2.1:18081\r\n\r\n')
        reply = await asyncio.wait_for(reader.read(), 3)
        self.assertIn(b'204 No Content\r\nX-Check: android-upstream', reply)
        self.assertEqual(self.log.read_text(), 'GET /android-check\n')

    async def test_other_paths_do_not_count(self):
        reader, writer = await asyncio.open_connection(*self.address)
        self.addCleanup(writer.close)
        writer.write(b'GET http://192.0.2.1:18081/other HTTP/1.1\r\n\r\n')
        self.assertEqual(await asyncio.wait_for(reader.read(), 3), b'')
        self.assertFalse(self.log.exists())


if __name__ == '__main__':
    unittest.main()
