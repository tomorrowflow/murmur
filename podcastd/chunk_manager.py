from __future__ import annotations

from config import cfg

# Each part may be this much longer than the one before it. Part n+1 is
# generated while part n plays, so growth * (generation secs / audio secs) must
# stay below 1. Large Q4 measures 0.64 on the RTX 3090 at 10 diffusion steps:
# 1.4 * 0.64 = 0.9, which leaves a little time for MP3 conversion and download.
PART_GROWTH = 1.4


def split_into_chunks(
    script: list[dict],
    target_words: int | None = None,
    first_words: int | None = None,
) -> list[list[dict]]:
    """Split a script into parts of at most `target_words`, never inside a turn.

    With `first_words`, the first part closes as soon as it has that many words,
    so playback starts early, and later parts grow by PART_GROWTH up to
    `target_words`, so generation stays ahead of playback."""
    target = target_words or cfg.CHUNK_TARGET_WORDS
    chunks: list[list[dict]] = []
    current: list[dict] = []
    count = 0
    limit = float(target)

    def close() -> None:
        nonlocal current, count, limit
        chunks.append(current)
        if first_words:
            limit = min(target, count * PART_GROWTH)
        current, count = [], 0

    for line in script:
        word_count = len(line["text"].split())
        filling_first = bool(first_words) and not chunks
        if current and not filling_first and count + word_count > limit:
            close()
        current.append(line)
        count += word_count
        if filling_first and count >= first_words:
            close()

    if current:
        chunks.append(current)

    return chunks
