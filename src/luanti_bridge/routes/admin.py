from pathlib import Path
from uuid import UUID

from fastapi import APIRouter, Depends, Request, Response
from fastapi.responses import FileResponse

from luanti_bridge.auth import require_admin
from luanti_bridge.errors import ApiError
from luanti_bridge.models import WorldRename
from luanti_bridge.service import WorldView

_ADMIN_HTML = Path(__file__).resolve().parent.parent / "static" / "admin.html"

page_router = APIRouter()
router = APIRouter(prefix="/admin", dependencies=[Depends(require_admin)])


def _world_json(view: WorldView) -> dict:
    controls = [
        {"id": control.control_id, "kind": control.kind, "label": control.label}
        for control in sorted(view.controls, key=lambda control: control.control_id)
    ]
    return {
        "uuid": view.uuid,
        "name": view.name,
        "display_name": view.display_name,
        "mod_version": view.mod_version,
        "blocked": view.blocked,
        "online": view.online,
        "last_seen": view.last_seen,
        "controls": controls,
    }


@page_router.get("/admin")
def admin_page() -> FileResponse:
    return FileResponse(_ADMIN_HTML, media_type="text/html")


@router.get("/worlds")
def list_worlds(request: Request) -> list[dict]:
    views = request.app.state.service.list_world_views()
    return [_world_json(view) for view in views]


@router.patch("/worlds/{world_uuid}")
def rename_world(
    world_uuid: UUID, payload: WorldRename, request: Request
) -> dict:
    view = request.app.state.service.rename_world(
        str(world_uuid), payload.display_name
    )
    if view is None:
        raise ApiError(404, "not_found")
    return _world_json(view)


@router.delete("/worlds/{world_uuid}")
def delete_world(world_uuid: UUID, request: Request) -> Response:
    if not request.app.state.service.block_world(str(world_uuid)):
        raise ApiError(404, "not_found")
    return Response(status_code=204)


@router.post("/worlds/{world_uuid}/unblock")
def unblock_world(world_uuid: UUID, request: Request) -> dict:
    view = request.app.state.service.unblock_world(str(world_uuid))
    if view is None:
        raise ApiError(404, "not_found")
    return _world_json(view)
