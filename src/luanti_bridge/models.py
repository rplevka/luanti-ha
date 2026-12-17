import re
from typing import Any, Literal
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field, StrictBool, StrictInt, field_validator, model_validator


MAX_PLAYERS = 64
MAX_CONTROLS = 128
MAX_LABEL = 80
CONTROL_KINDS = {"lever", "lamp", "blinds", "button", "switch"}
CONTROL_ID_RE = re.compile(r"^(?:b_(?:m?\d+)_(?:m?\d+)_(?:m?\d+)|s_[a-z0-9_]{1,40})$")


class _StrictModel(BaseModel):
    model_config = ConfigDict(extra="forbid")


def _strip(value: Any) -> Any:
    return value.strip() if isinstance(value, str) else value


def _check_numeric(value: Any) -> Any:
    if isinstance(value, bool) or isinstance(value, str):
        raise ValueError("must be a number, not a boolean or string")
    return value


class PlayerState(_StrictModel):
    name: str = Field(min_length=1, max_length=64)
    hp: float = Field(allow_inf_nan=False)
    natural_light: StrictInt | None = Field(default=None, ge=0, le=15)
    light_level: StrictInt | None = Field(default=None, ge=0, le=15)

    @field_validator("name", mode="before")
    @classmethod
    def _strip_name(cls, value: Any) -> Any:
        return _strip(value)

    @field_validator("hp", mode="before")
    @classmethod
    def _validate_hp(cls, value: Any) -> Any:
        return _check_numeric(value)


class ControlPayload(_StrictModel):
    id: str = Field(max_length=64, pattern=CONTROL_ID_RE.pattern)
    kind: Literal["lever", "lamp", "blinds", "button", "switch"]
    label: str = Field(min_length=1, max_length=MAX_LABEL)
    state: StrictBool | None = None

    @field_validator("label", mode="before")
    @classmethod
    def _strip_label(cls, value: Any) -> Any:
        return _strip(value)

    @model_validator(mode="after")
    def _check_state(self) -> "ControlPayload":
        if self.kind == "button":
            if self.state is not None:
                raise ValueError("button state must be omitted")
        elif self.state is None:
            raise ValueError("state is required")
        return self


class SyncRequest(_StrictModel):
    name: str = Field(min_length=1, max_length=64)
    session_id: UUID
    mod_version: str = Field(min_length=1, max_length=32)
    time_of_day: float = Field(ge=0, lt=1)
    players: list[PlayerState] = Field(default_factory=list, max_length=MAX_PLAYERS)
    controls: list[ControlPayload] = Field(default_factory=list, max_length=MAX_CONTROLS)
    acks: list[UUID] = Field(default_factory=list)

    @field_validator("name", "mod_version", mode="before")
    @classmethod
    def _strip_text(cls, value: Any) -> Any:
        return _strip(value)

    @field_validator("players", "controls", mode="before")
    @classmethod
    def _null_lists_are_empty(cls, value: Any) -> Any:
        return [] if value is None else value

    @field_validator("time_of_day", mode="before")
    @classmethod
    def _validate_time_of_day(cls, value: Any) -> Any:
        return _check_numeric(value)

    @model_validator(mode="after")
    def _check_unique_control_ids(self) -> "SyncRequest":
        ids = [control.id for control in self.controls]
        if len(set(ids)) != len(ids):
            raise ValueError("control ids must be unique")
        return self


class CommandOut(_StrictModel):
    id: str
    control: str
    action: Literal["on", "off", "open", "close", "press"]


class SyncResponse(_StrictModel):
    commands: list[CommandOut]


class WorldRename(_StrictModel):
    display_name: str = Field(min_length=1, max_length=MAX_LABEL)

    @field_validator("display_name", mode="before")
    @classmethod
    def _strip_display_name(cls, value: Any) -> Any:
        return _strip(value)
