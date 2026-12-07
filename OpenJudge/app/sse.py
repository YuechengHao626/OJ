"""Async result streams. One PostgreSQL listener serves all local clients."""

import asyncio
import json
import logging
import os
import uuid
from collections import defaultdict
from contextlib import asynccontextmanager, suppress

import asyncpg
import boto3
import jwt
from sqlalchemy.engine import make_url
from starlette.applications import Starlette
from starlette.requests import Request
from starlette.responses import JSONResponse, StreamingResponse
from starlette.routing import Route

from app.utils.database_url import get_database_url


logger = logging.getLogger(__name__)


class SubmissionHub:
    def __init__(self):
        self.pool = None
        self.listener_ready = False
        self.subscribers = defaultdict(set)
        self.background_tasks = []

    async def start(self):
        url = make_url(await asyncio.to_thread(get_database_url))
        settings = dict(
            user=url.username,
            password=url.password,
            host=url.host,
            port=url.port or 5432,
            database=url.database,
        )
        self.pool = await asyncpg.create_pool(**settings, min_size=1, max_size=5)
        self.background_tasks = [
            asyncio.create_task(self.listen(settings)),
            asyncio.create_task(self.reconcile()),
        ]
        if os.getenv('SSE_METRICS_ENABLED') == 'true':
            self.background_tasks.append(asyncio.create_task(self.report_connections()))

    async def stop(self):
        for task in self.background_tasks:
            task.cancel()
        for task in self.background_tasks:
            with suppress(asyncio.CancelledError):
                await task
        if self.pool:
            await self.pool.close()

    def publish(self, submission_id, result):
        for queue in tuple(self.subscribers.get(submission_id, ())):
            try:
                queue.put_nowait((submission_id, result))
            except asyncio.QueueFull:
                # The periodic database reconciliation catches a missed event.
                logger.warning("SSE client queue full for %s", submission_id)

    async def listen(self, settings):
        while True:
            connection = None
            try:
                connection = await asyncpg.connect(**settings)
                disconnected = asyncio.Event()
                connection.add_termination_listener(lambda _: disconnected.set())
                await connection.add_listener('submission_updates', self.on_notification)
                self.listener_ready = True
                while not disconnected.is_set():
                    try:
                        await asyncio.wait_for(disconnected.wait(), timeout=30)
                    except asyncio.TimeoutError:
                        await connection.execute('SELECT 1')
            except asyncio.CancelledError:
                raise
            except Exception:
                logger.exception("PostgreSQL listener disconnected; reconnecting")
            finally:
                self.listener_ready = False
                if connection and not connection.is_closed():
                    await connection.close()
            await asyncio.sleep(2)

    def on_notification(self, _connection, _pid, _channel, payload):
        try:
            data = json.loads(payload)
            submission_id, result = data['id'], data['result']
        except (ValueError, TypeError, KeyError):
            # Workers from the previous deployment send only a UUID.
            asyncio.create_task(self.reconcile_ids([payload]))
            return
        self.publish(submission_id, result)

    async def reconcile_ids(self, ids):
        if not ids:
            return
        async with self.pool.acquire() as connection:
            rows = await connection.fetch(
                "SELECT submission_id, result FROM analysis_tasks "
                "WHERE submission_id = ANY($1::text[]) AND result <> 'pending'",
                ids,
            )
        for row in rows:
            self.publish(row['submission_id'], row['result'])

    async def reconcile(self):
        while True:
            await asyncio.sleep(30)
            ids = list(self.subscribers)
            try:
                for offset in range(0, len(ids), 500):
                    await self.reconcile_ids(ids[offset:offset + 500])
            except asyncio.CancelledError:
                raise
            except Exception:
                logger.exception("SSE reconciliation failed")

    async def report_connections(self):
        cloudwatch = boto3.client('cloudwatch')
        while True:
            connections = len({queue for listeners in self.subscribers.values() for queue in listeners})
            try:
                await asyncio.to_thread(
                    cloudwatch.put_metric_data,
                    Namespace='OpenJudge',
                    MetricData=[{
                        'MetricName': 'ActiveSSEConnections',
                        'Dimensions': [{'Name': 'ServiceName', 'Value': 'openjudge-sse'}],
                        'Value': connections,
                        'Unit': 'Count',
                    }],
                )
            except asyncio.CancelledError:
                raise
            except Exception:
                logger.exception("SSE connection metric publish failed")
            await asyncio.sleep(60)


hub = SubmissionHub()


@asynccontextmanager
async def lifespan(_app):
    await hub.start()
    try:
        yield
    finally:
        await hub.stop()


async def health(_request):
    if hub.listener_ready:
        return JSONResponse({'status': 'ok'})
    return JSONResponse({'status': 'unavailable'}, status_code=503)


async def submission_events(request: Request):
    token = request.cookies.get('access_token')
    try:
        claims = jwt.decode(token, os.environ['SECRET_KEY'], algorithms=['HS256'])
        user_id = int(claims['user_id'])
    except (jwt.PyJWTError, KeyError, TypeError, ValueError):
        return JSONResponse({'error': 'unauthorized'}, status_code=401)

    raw_ids = list(dict.fromkeys(request.query_params.get('ids', '').split(',')))
    if not raw_ids or len(raw_ids) > 100:
        return JSONResponse({'error': 'invalid_submission_ids'}, status_code=400)
    try:
        ids = [str(uuid.UUID(value)) for value in raw_ids]
    except ValueError:
        return JSONResponse({'error': 'invalid_submission_ids'}, status_code=400)

    async with hub.pool.acquire() as connection:
        rows = await connection.fetch(
            'SELECT submission_id, result FROM analysis_tasks '
            'WHERE user_id = $1 AND submission_id = ANY($2::text[])',
            user_id, ids,
        )
    if len(rows) != len(ids):
        return JSONResponse({'error': 'forbidden'}, status_code=403)

    queue = asyncio.Queue(maxsize=128)
    pending = set(ids)
    for submission_id in pending:
        hub.subscribers[submission_id].add(queue)

    async def events():
        try:
            yield 'retry: 1000\n\n'
            # Register first, then read current state: this closes the LISTEN race.
            async with hub.pool.acquire() as connection:
                current = await connection.fetch(
                    'SELECT submission_id, result FROM analysis_tasks '
                    'WHERE user_id = $1 AND submission_id = ANY($2::text[])',
                    user_id, ids,
                )
            for row in current:
                if row['result'] != 'pending' and row['submission_id'] in pending:
                    pending.remove(row['submission_id'])
                    yield result_event(row['submission_id'], row['result'])
            while pending:
                try:
                    submission_id, result = await asyncio.wait_for(queue.get(), timeout=15)
                    if submission_id in pending:
                        pending.remove(submission_id)
                        yield result_event(submission_id, result)
                except asyncio.TimeoutError:
                    yield ': keepalive\n\n'
        finally:
            for submission_id in ids:
                listeners = hub.subscribers.get(submission_id)
                if listeners:
                    listeners.discard(queue)
                    if not listeners:
                        hub.subscribers.pop(submission_id, None)

    return StreamingResponse(
        events(),
        media_type='text/event-stream',
        headers={'Cache-Control': 'no-cache', 'X-Accel-Buffering': 'no'},
    )


def result_event(submission_id, result):
    return f'event: result\ndata: {json.dumps({"id": submission_id, "result": result})}\n\n'


app = Starlette(
    routes=[
        Route('/health', health),
        Route('/api/submission/events', submission_events),
    ],
    lifespan=lifespan,
)
