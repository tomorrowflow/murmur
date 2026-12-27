"""Progress-bar percent for work whose size is only estimated.

The bar follows the work linearly up to 85 %. Past that the estimate may be
short, so the bar keeps creeping towards 99 % instead of parking at a cap; the
finished stage replaces it at 100 %.
"""
import math

LINEAR_UNTIL = 85
CEILING = 99


def percent(done: float, expected: float) -> int:
    if expected <= 0:
        return -1
    linear = done / expected * 100
    if linear <= LINEAR_UNTIL:
        return max(0, int(linear))
    # Each further 30 % of the estimate halves the remaining gap to the ceiling.
    overshoot = (linear - LINEAR_UNTIL) / 30
    return min(CEILING - 1, int(CEILING - (CEILING - LINEAR_UNTIL) * math.pow(0.5, overshoot)))


def script_tokens(target_minutes: int) -> int:
    """Expected output tokens of the script, thinking excluded.

    The prompt asks for ~150 spoken words a minute in turns of ~30 words. One
    word is ~1.3 tokens, and each turn's JSON wrapper ({"speaker": …, "text": …})
    adds ~20 tokens, so ~2 tokens a spoken word."""
    return max(300, target_minutes * 150 * 2)
