from pydantic import BaseModel


class Memory(BaseModel):
    id: str
    content: str
