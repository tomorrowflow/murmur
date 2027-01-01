from __future__ import annotations

import json
import logging
from collections.abc import Callable
from pathlib import Path

from audio_generator import generate_audio, GeneratedAudio, ProgressCallback, resolve_preset
from audio_stream import AudioCallback
from chunk_manager import split_into_chunks
from script_generator import sanitize_dialogue
from config import cfg
from llm_client import LLMProgressCallback, llm_chat
from session import PodcastSession, SessionState
from web_search import format_search_results, search

log = logging.getLogger(__name__)

SYSTEM_PROMPT = (Path(__file__).parent / "prompts" / "interrupt_system.txt").read_text()


async def handle_interrupt(
    session: PodcastSession,
    question: str,
    on_progress: ProgressCallback = None,
    on_llm_progress: LLMProgressCallback = None,
    audio_relay: Callable[[list[dict]], AudioCallback] | None = None,
) -> tuple[GeneratedAudio, list[dict]]:
    """Process a user interrupt.

    Returns (audio, interrupt_response_lines).
    audio_relay(lines) gives the callback that streams the answer's audio.
    Also mutates session: splices revised script into remaining chunks.
    """
    session.state = SessionState.INTERRUPTED
    session.interrupt_history.append({"question": question})

    # Enrich with web search if enabled for this session
    web_context = ""
    if session.web_search_enabled:
        search_results = await search(question)
        web_context = format_search_results(search_results)

    context = {
        "original_topic": session.title,
        "full_original": session.original_script[:50],  # first 50 lines for context
        "delivered_so_far": session.delivered_lines,
        "pending_script": session.remaining_chunks_flat(),
        "prior_interrupts": session.interrupt_history,
        "user_question": question,
    }

    host_a = getattr(session, "host_a_name", cfg.HOST_A_NAME)
    host_b = getattr(session, "host_b_name", cfg.HOST_B_NAME)
    system = SYSTEM_PROMPT.format(
        HOST_A_NAME=host_a,
        HOST_B_NAME=host_b,
    )
    user_msg = f"Conversation context:\n\n{json.dumps(context, indent=2)}"
    if web_context:
        user_msg += f"\n\n{web_context}\n\nUse the web search results above to inform and enrich the hosts' response where relevant. Cite specific facts naturally in conversation."

    raw = await llm_chat(system=system, user=user_msg, model=cfg.LLM_MODEL, on_progress=on_llm_progress)
    log.debug("Interrupt LLM raw response: %s", raw[:500])
    result = _parse_interrupt_response(raw)

    interrupt_lines = result["interrupt_response"]
    for line in interrupt_lines:
        if "text" in line:
            line["text"] = sanitize_dialogue(line["text"])
    revised = result.get("revised_remaining", [])
    for line in revised:
        if "text" in line:
            line["text"] = sanitize_dialogue(line["text"])

    # Generate audio using the same model the user selected for this session
    interrupt_model, interrupt_quantize = resolve_preset(session.model_preset)
    audio = await generate_audio(
        interrupt_lines,
        seed=cfg.VOICE_SEED_A,
        model=interrupt_model,
        quantize_llm=interrupt_quantize,
        on_progress=on_progress,
        host_a_name=getattr(session, "host_a_name", None),
        on_audio=audio_relay(interrupt_lines) if audio_relay else None,
    )

    # Splice revised script into remaining chunks.
    # Always replace everything after the current chunk — even if revised is empty,
    # we need to invalidate stale prefetched audio.
    remaining_start = session.current_chunk_index + 1
    new_chunks = split_into_chunks(revised) if revised else []
    session.chunks = session.chunks[:remaining_start] + new_chunks
    # Invalidate all prefetched audio + delivered-lines bookkeeping for replaced chunks
    session.chunk_audio_files = {
        k: v for k, v in session.chunk_audio_files.items() if k < remaining_start
    }
    session.invalidate_after(session.current_chunk_index)
    log.info("Script revised: %d new chunks from index %d", len(new_chunks), remaining_start)

    session.interrupt_history[-1]["response"] = interrupt_lines
    session.state = SessionState.INTERRUPT_READY

    return audio, interrupt_lines


def _parse_interrupt_response(raw: str) -> dict:
    text = raw.strip()
    if text.startswith("```"):
        text = text.split("\n", 1)[1] if "\n" in text else text[3:]
    if text.endswith("```"):
        text = text[:-3]
    text = text.strip()

    start = text.find("{")
    end = text.rfind("}")
    if start == -1 or end == -1:
        raise ValueError(f"No JSON object in interrupt response: {text[:200]}...")

    json_text = text[start : end + 1]
    # Reuse the same JSON repair from script_generator
    from script_generator import _repair_json
    json_text = _repair_json(json_text)

    data = json.loads(json_text)

    if "interrupt_response" not in data:
        raise ValueError("Missing 'interrupt_response' in LLM output")

    return data
