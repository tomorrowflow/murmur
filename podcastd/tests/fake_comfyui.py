"""A stand-in for ComfyUI: one job at a time, over the real HTTP and WebSocket API."""
import asyncio
import json

from aiohttp import web


class FakeComfyUI:
    """`script(prompt_id, send)` is the node's work; cancel it with /interrupt."""

    def __init__(self, script, nodes=()):
        self.script = script
        self.nodes = nodes
        self.sockets = {}
        self.history = {}
        self.posted = []
        self.calls = []
        self.running = {}

    async def start(self):
        app = web.Application()
        app.router.add_get("/ws", self._ws)
        app.router.add_get("/object_info/{node}", self._object_info)
        app.router.add_post("/prompt", self._prompt)
        app.router.add_post("/queue", self._queue)
        app.router.add_post("/interrupt", self._interrupt)
        app.router.add_get("/history/{id}", self._history)
        self.runner = web.AppRunner(app, shutdown_timeout=0.1)
        await self.runner.setup()
        site = web.TCPSite(self.runner, "127.0.0.1", 0)
        await site.start()
        return f"http://127.0.0.1:{site._server.sockets[0].getsockname()[1]}"

    async def stop(self):
        await self.runner.cleanup()

    async def _ws(self, request):
        ws = web.WebSocketResponse()
        await ws.prepare(request)
        self.sockets[request.query["clientId"]] = ws
        async for _ in ws:
            pass
        return ws

    async def _prompt(self, request):
        body = await request.json()
        self.posted.append(body)
        pid = body["prompt_id"]
        self.running[pid] = asyncio.create_task(self._run(pid, body.get("client_id")))
        return web.json_response({"prompt_id": pid})

    async def _run(self, pid, client_id):
        async def send(event, **data):
            targets = [self.sockets[client_id]] if client_id else list(self.sockets.values())
            for ws in targets:
                if not ws.closed:
                    await ws.send_str(json.dumps({"type": event, "data": {"prompt_id": pid, **data}}))

        try:
            await self.script(pid, send)
            self.history[pid] = {
                "status": {"status_str": "success"},
                "outputs": {"2": {"audio": [{"filename": f"{pid}.flac"}]}},
            }
        except asyncio.CancelledError:
            self.history[pid] = {"status": {"status_str": "error"}, "outputs": {}}
            await send("execution_interrupted")
        finally:
            self.running.pop(pid, None)
        await send("executing", node=None)

    async def _queue(self, request):
        self.calls.append(("queue", await request.json()))
        return web.Response()

    async def _interrupt(self, request):
        body = json.loads(await request.text() or "{}")
        self.calls.append(("interrupt", body))
        for pid, task in list(self.running.items()):
            if body.get("prompt_id") in (None, pid):
                task.cancel()
        return web.Response()

    async def _object_info(self, request):
        node = request.match_info["node"]
        return web.json_response({node: {}} if node in self.nodes else {})

    async def _history(self, request):
        pid = request.match_info["id"]
        return web.json_response({pid: self.history[pid]} if pid in self.history else {})
