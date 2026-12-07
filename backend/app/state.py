from dataclasses import dataclass
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from app.services.analysis import AnalysisWorker
    from app.services.embeddings import ClapEncoder
    from app.services.vectors import VectorIndex


@dataclass
class AppState:
    index: "VectorIndex | None" = None
    encoder: "ClapEncoder | None" = None
    worker: "AnalysisWorker | None" = None

    @property
    def clap_ready(self) -> bool:
        return self.encoder is not None and self.encoder.available


state = AppState()
