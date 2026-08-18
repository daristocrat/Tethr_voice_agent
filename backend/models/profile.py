from pydantic import BaseModel


class Profile(BaseModel):
    id: str
    data: dict
