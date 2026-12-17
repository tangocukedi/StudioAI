"""Planning estimates for H200 jobs, in USD cents, independent of Modal billing."""

from math import ceil

from inference.video_model import DEFAULT_FRAMES, FRAME_OPTIONS

CONFIRM_CENTS = 150
# Round up the measured short swap and use provisional allowances for faster modes.
SHORT_CLIP_CENTS = {"standard": 250, "draft": 150, "turbo": 100}
ESTIMATES = {
    quality: {str(frames): ceil(cents * frames / DEFAULT_FRAMES) for frames in FRAME_OPTIONS}
    for quality, cents in SHORT_CLIP_CENTS.items()
}


class BudgetExceeded(Exception):
    pass


class ConfirmationRequired(Exception):
    pass
