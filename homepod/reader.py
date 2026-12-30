"""Read a HomePod's timeline over AirPlay 2 / MRP. No playback commands."""
import asyncio
import hashlib
import json
import logging
import math
import os
import signal
import sys
import time

import pyatv
from pyatv.const import DeviceState, MediaType, Protocol
from pyatv.storage.memory_storage import MemoryStorage


def emit(state, **fields):
    print(json.dumps(dict(state=state, time=time.time(), **fields),
                     ensure_ascii=True, allow_nan=False), flush=True)


def identity(pod):
    # Keep addresses / hardware identifiers out of logs and app preferences.
    return hashlib.sha256(pod.identifier.encode()).hexdigest()


def position(metadata, track, now):
    # pyatv 0.18 truncates Playing.position to seconds. Use the same MRP
    # timestamp before truncation, falling back to its public value if absent.
    coarse = track.position
    try:
        field = metadata.get(Protocol.MRP).psm.playing.metadata_field
        value = field('elapsedTime') or 0.0
        stamp = field('elapsedTimeTimestamp')
        if stamp and track.device_state == DeviceState.Playing and field('playbackRate'):
            value += now - (stamp + 978307200.0)
        if stamp and math.isfinite(value) and (coarse is None or abs(value - coarse) < 1.1):
            return max(0.0, value)
    except (AttributeError, TypeError, ValueError):
        pass
    return coarse


class Listener:
    def __init__(self):
        self.lost = asyncio.Event()

    def connection_lost(self, exception):
        self.lost.set()

    def connection_closed(self):
        self.lost.set()


async def follow(pod, storage):
    dev = await asyncio.wait_for(pyatv.connect(
        pod, asyncio.get_running_loop(), protocol=Protocol.AirPlay, storage=storage), 12)
    listener = Listener()
    dev.listener = listener
    try:
        name = pod.name[:80]
        token = identity(pod)
        while not listener.lost.is_set():
            track = await asyncio.wait_for(dev.metadata.playing(), 4)
            now = time.time()
            pos = position(dev.metadata, track, now)
            active = track.device_state == DeviceState.Playing
            if (track.device_state in (DeviceState.Playing, DeviceState.Paused)
                    and track.media_type != MediaType.Video and track.title and track.artist
                    and pos is not None and math.isfinite(pos)
                    and (not track.total_time or pos <= track.total_time + 2)):
                emit("playing" if active else "paused", name=name, token=token,
                     title=track.title[:512], artist=track.artist[:512],
                     album=(track.album or '')[:512], position=round(max(0, pos), 4),
                     duration=max(0, track.total_time or 0))
            else:
                emit("idle", name=name, token=token)
            await asyncio.sleep(0.4 if active else 0.8)
    finally:
        await asyncio.gather(*dev.close(), return_exceptions=True)


async def monitor(target):
    delay = 2
    while True:
        try:
            emit('searching')
            storage = MemoryStorage()
            found = await pyatv.scan(asyncio.get_running_loop(), timeout=4,
                                     protocol=Protocol.AirPlay, storage=storage)
            pods = {identity(p): p for p in found if p.identifier and
                    p.device_info.model.name.startswith('HomePod')}
            if not target and len(pods) == 1:
                target = next(iter(pods))
            if target not in pods:
                emit('offline', choices={k:p.name[:80] for k,p in pods.items()})
            else:
                emit('connecting', name=pods[target].name[:80])
                started = time.monotonic()
                await follow(pods[target], storage)
                if time.monotonic() - started > 10:
                    delay = 2
                emit('offline')
        except Exception as exc:
            emit('error', reason=type(exc).__name__)
        await asyncio.sleep(delay)
        delay = min(45, delay * 2)


async def main(target):
    parent = os.getppid()
    task = asyncio.create_task(monitor(target))
    loop = asyncio.get_running_loop()
    loop.add_signal_handler(signal.SIGTERM, task.cancel)
    try:
        while parent != 1 and os.getppid() == parent and not task.done():
            await asyncio.sleep(1)
    finally:
        task.cancel()
        await asyncio.gather(task, return_exceptions=True)


if __name__ == '__main__':
    logging.disable(logging.CRITICAL)
    asyncio.run(main(sys.argv[1] if len(sys.argv) > 1 else ''))
