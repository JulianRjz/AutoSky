"""Mock only. No credentials, real images or desktop actions."""
import asyncio, json, sys, time, base64
from websockets.asyncio.server import serve

async def run():
    frames, events = [], []
    async def handler(ws):
        buffered = commits = 0
        confirmed = False
        async for raw in ws:
            msg = json.loads(raw)
            event = msg['type']
            events.append(event)
            if event == "session.update":
                if msg["session"]["turn_detection"] is not None:
                    await ws.send(json.dumps({"type":"session.created"}))
                    for name in ["input_audio_buffer.speech_started","input_audio_buffer.speech_stopped","response.created"]:
                        await ws.send(json.dumps({"type":name}))
                    await ws.send(json.dumps({"type":"response.output_text.done","text":'{"action":"wait","duration":0.3}'}))
                    continue
                await ws.send(json.dumps({"type":"session.created"}))
            elif event == "input_audio_buffer.append":
                buffered += len(base64.b64decode(msg["audio"]))
            elif event == "input_audio_buffer.commit":
                commits += 1
                assert buffered >= 32000, f"too little PCM: {buffered}"
                buffered = 0
                if commits == 1:
                    await ws.send(json.dumps({"type":"error","error":{"message":"Error committing input audio buffer: buffer too small, or have no audio."}}))
                else:
                    await asyncio.sleep(.05)
                    confirmed = True
                    await ws.send(json.dumps({"type":"input_audio_buffer.committed"}))
            elif event == "input_image_buffer.append":
                assert buffered > 0
                frames.append((msg["image"], time.monotonic()))
            elif event == "response.create":
                assert confirmed
                confirmed = False
                assert events[-3:] == ["input_audio_buffer.commit","conversation.item.create","response.create"]
                turn = events.count("response.create")
                text = '[{"action":"click","x":234,"y":290},{"action":"wait","duration":1.5}]' if turn == 1 else '{"actions":[{"action":"done"}]}'
                await ws.send(json.dumps({"type":"response.created","response":{"id":str(turn)}}))
                await ws.send(json.dumps({"type":"response.text.done","text":text}))
                await ws.send(json.dumps({"type":"response.done","response":{"status":"completed","output":[{"content":[{"text":text}]}]}}))
    async with serve(handler, "127.0.0.1", 0) as server:
        proc = await asyncio.create_subprocess_exec(sys.argv[1], str(server.sockets[0].getsockname()[1]))
        try:
            assert await asyncio.wait_for(proc.wait(), 12) == 0
        finally:
            if proc.returncode is None:
                proc.kill()
                await proc.wait()
    assert [name for name, _ in frames] == ["A", "C", "C", "D"], frames
    assert events.count("response.create") == 2
    assert events.count("input_audio_buffer.commit") == 3
    assert frames[1][1] - frames[0][1] >= 1.025
    print("PASS: WebSocket manual turns, fresh frame verification, action array, duplicate suppression")
asyncio.run(run())
