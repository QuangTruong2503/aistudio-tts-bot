"""Split a chapter while preserving the paragraph breaks in its source text."""

import unicodedata


LEGACY_SPLIT = "legacy-210"
BALANCED_SPLIT = "balanced-24s-v1"
LEGACY_MAX_BYTES = 210
MAX_BALANCED_BYTES = 320
MAX_INFERENCE_SECONDS = 24


def split_paragraph(paragraph, max_bytes=LEGACY_MAX_BYTES):
    """Keep the original splitting behavior for previously saved batches."""
    words = paragraph.split()
    start = 0
    while start < len(words):
        end = start
        preferred_end = start
        size = 0
        while end < len(words):
            word_size = len(words[end].encode("utf-8")) + (end > start)
            if end > start and size + word_size > max_bytes:
                break
            size += word_size
            if size >= max_bytes // 2 and words[end].rstrip('"\'”’»').endswith((".", "!", "?", ";", ":", ",", "…")):
                preferred_end = end + 1
            end += 1
        if end < len(words) and preferred_end > start:
            end = preferred_end
        yield " ".join(words[start:end])
        start = end


def boundary_cost(word):
    word = word.rstrip('"\'”’»)]')
    if word.endswith((".", "!", "?", "…", "。", "！", "？")):
        return 0
    if word.endswith((";", ":")):
        return 1
    if word.endswith(","):
        return 2
    return 8


def split_balanced(paragraph, max_bytes):
    if len(paragraph.encode("utf-8")) <= max_bytes:
        return [paragraph]

    words = paragraph.split()
    byte_offsets = [0]
    for word in words:
        byte_offsets.append(byte_offsets[-1] + len(word.encode("utf-8")) + 1)

    # Find the lowest-cost complete path through the paragraph. Balancing both
    # sides of each cut avoids leaving a tiny fragment at the end of a sentence.
    count = len(words)
    cuts = [0] * count
    costs = [float("inf")] * count + [0.0]
    boundary_costs = [boundary_cost(word) for word in words]
    preferred_minimum = max(1, max_bytes * 0.45)
    for start in range(count - 1, -1, -1):
        for end in range(start + 1, count + 1):
            size = byte_offsets[end] - byte_offsets[start] - 1
            if size > max_bytes and end > start + 1:
                break
            cut_cost = boundary_costs[end - 1] if end < count else 0
            shortfall = max(0, 1 - size / preferred_minimum)
            cost = 10 + cut_cost + 6 * shortfall**2 + costs[end]
            if cost <= costs[start]:
                costs[start], cuts[start] = cost, end

    chunks = []
    start = 0
    while start < count:
        end = cuts[start]
        chunks.append(" ".join(words[start:end]))
        start = end
    return chunks


def reference_chunk_budget(reference_seconds, reference_bytes, speed):
    # F5-TTS estimates the generated duration from the text/audio ratio of the
    # reference. Allow room for both the reference and newly generated speech.
    available = MAX_INFERENCE_SECONDS - reference_seconds
    estimated_bytes = int(available * reference_bytes * speed / reference_seconds)
    return max(1, min(MAX_BALANCED_BYTES, estimated_bytes))


def story_chunks(story, *, max_bytes=LEGACY_MAX_BYTES, splitting=LEGACY_SPLIT):
    story = unicodedata.normalize("NFC", story).lower()
    split = split_balanced if splitting == BALANCED_SPLIT else split_paragraph
    jobs = []
    for line in story.splitlines():
        paragraph = " ".join(line.split())
        if not paragraph:
            continue
        chunks = list(split(paragraph, max_bytes))
        jobs.extend((text, index == len(chunks) - 1) for index, text in enumerate(chunks))
    return jobs
