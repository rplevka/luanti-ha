from uuid import UUID

from fastapi import APIRouter, Depends, Request

from luanti_bridge.auth import require_bridge
from luanti_bridge.models import SyncRequest, SyncResponse

router = APIRouter()


@router.post(
    "/v1/worlds/{world_uuid}/sync",
    response_model=SyncResponse,
    dependencies=[Depends(require_bridge)],
)
def sync_world(
    world_uuid: UUID, payload: SyncRequest, request: Request
) -> SyncResponse:
    service = request.app.state.service
    clock = request.app.state.clock
    return service.sync_world(str(world_uuid), payload, clock())
