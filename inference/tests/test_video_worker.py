import sys
from unittest.mock import Mock

import pytest

from inference.video_app import configure_canvas, video_canvas


@pytest.mark.parametrize(
    "resolution,edge,area",
    [
        ("480p", 480, 480 * 864),
        ("540p", 544, 544 * 960),
        ("720p", 720, 720 * 1280),
        ("native", 768, 768 * 1344),
    ],
)
def test_resolution_and_auto_reset(
    monkeypatch: pytest.MonkeyPatch, resolution: str, edge: int, area: int
) -> None:
    pipe = Mock(canvas_multiple=32)

    def update(**settings: int) -> None:
        for key, value in settings.items():
            setattr(pipe.config, key, value)

    pipe.update_components.side_effect = update
    module = Mock()
    monkeypatch.setitem(
        sys.modules, "diffusers.modular_pipelines.minimax_h3.modular_pipeline", module
    )
    for turbo_swap in [True, False]:
        configure_canvas(pipe, resolution, turbo_swap=turbo_swap)
        video_canvas(pipe, 576, 1024)
        module.resolve_canvas_size.assert_called_with(576, 1024, 32, edge, area)
        configure_canvas(pipe, "auto", turbo_swap=turbo_swap)
        assert pipe.config.canvas_short_edge == (544 if turbo_swap else 768)
        assert pipe.config.canvas_max_pixels == (544 * 960 if turbo_swap else 768 * 1344)


def test_invalid_canvas_fails_before_pipeline_update() -> None:
    pipe = Mock()
    with pytest.raises(ValueError, match="Unsupported video resolution"):
        configure_canvas(pipe, "1080p", turbo_swap=False)
    pipe.update_components.assert_not_called()
