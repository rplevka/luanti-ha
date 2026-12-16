import secrets

from fastapi import Header, Request

from luanti_bridge.errors import ApiError


def _parse_bearer(authorization: str | None) -> str | None:
    if not authorization:
        return None
    parts = authorization.split(" ")
    if len(parts) != 2 or parts[0] != "Bearer" or not parts[1]:
        return None
    return parts[1]


def _require_token(authorization: str | None, expected: str) -> None:
    token = _parse_bearer(authorization)
    if token is None:
        raise ApiError(401, "invalid_token")
    if not secrets.compare_digest(token.encode("utf-8"), expected.encode("utf-8")):
        raise ApiError(401, "invalid_token")


def require_bridge(
    request: Request, authorization: str | None = Header(None)
) -> None:
    _require_token(authorization, request.app.state.settings.bridge_token)


def require_admin(request: Request, authorization: str | None = Header(None)) -> None:
    _require_token(authorization, request.app.state.settings.admin_token)
