import asyncio
import logging
from collections.abc import Callable
from contextlib import asynccontextmanager, suppress

from fastapi import FastAPI
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse, RedirectResponse

from luanti_bridge.clock import utc_now
from luanti_bridge.config import Settings
from luanti_bridge.db import Database
from luanti_bridge.errors import ApiError
from luanti_bridge.mqtt import MqttManager
from luanti_bridge.routes import admin, sync
from luanti_bridge.service import BridgeService


logger = logging.getLogger(__name__)


def create_app(
    settings: Settings | None = None,
    db: Database | None = None,
    clock: Callable[[], int] = utc_now,
    start_watchdog: bool = True,
    start_mqtt: bool = True,
    mqtt_manager=None,
) -> FastAPI:
    if settings is None:
        settings = Settings.from_env()
    if db is None:
        db = Database(settings.db_path)
    db.initialize()

    service = BridgeService(settings, db, publisher=None, clock=clock)

    mqtt = mqtt_manager
    if start_mqtt and mqtt is None:
        mqtt = MqttManager(settings, service)
    if mqtt is not None:
        service.set_publisher(mqtt)

    @asynccontextmanager
    async def lifespan(app: FastAPI):
        watchdog_task: asyncio.Task | None = None
        if start_watchdog:

            async def watchdog() -> None:
                while True:
                    await asyncio.sleep(1)
                    try:
                        service.expire_worlds(clock())
                    except Exception:
                        logger.exception("World expiry loop failed")

            watchdog_task = asyncio.create_task(watchdog())
        if start_mqtt and mqtt is not None:
            mqtt.start()
        try:
            yield
        finally:
            if watchdog_task is not None:
                watchdog_task.cancel()
                with suppress(asyncio.CancelledError):
                    await watchdog_task
            service.shutdown(clock())
            if start_mqtt and mqtt is not None:
                mqtt.stop()

    app = FastAPI(lifespan=lifespan)
    app.state.settings = settings
    app.state.db = db
    app.state.service = service
    app.state.mqtt = mqtt
    app.state.clock = clock

    @app.exception_handler(ApiError)
    async def handle_api_error(request, exc: ApiError) -> JSONResponse:
        return JSONResponse(
            status_code=exc.status_code,
            content={"error": exc.code, **exc.extra},
        )

    @app.exception_handler(RequestValidationError)
    async def handle_validation_error(
        request, exc: RequestValidationError
    ) -> JSONResponse:
        return JSONResponse(
            status_code=422, content={"error": "validation_error"}
        )

    @app.get("/healthz")
    def healthz() -> dict:
        return {"status": "ok"}

    @app.get("/")
    def root() -> RedirectResponse:
        return RedirectResponse(url="/admin", status_code=307)

    app.include_router(admin.page_router)
    app.include_router(sync.router)
    app.include_router(admin.router)
    return app
