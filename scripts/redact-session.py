#!/usr/bin/env python3
"""Redact PII with the official Desert Ant Redact LiteRT model.

Maintainer bridge for `ai-export session` on hosts without the Desert Ant CLI.
It reads text from stdin and writes the same JSON shape as `desertant redact --json`:
`{"redacted": "...", "items": [{"label", "original", "placeholder"}]}`.

Only the categories that ai-export keeps are emitted. ai-export restores every
other Desert Ant label, so names, addresses, emails, and URLs stay untouched.

Requirements: ai-edge-litert, tokenizers, and numpy. The Windows wrapper uses uv
to provide them. The model files live under `%LOCALAPPDATA%\\ai-export\\models\\redact`
or `AI_EXPORT_REDACT_MODEL_DIR`:

- redact.tflite
- tokenizer.json
- config.json
"""

from __future__ import annotations

import json
import os
import re
import sys
from pathlib import Path

import numpy as np
from ai_edge_litert.interpreter import Interpreter
from tokenizers import Tokenizer

APPROVED = {
    "CREDIT_CARD",
    "BANK_ACCOUNT",
    "PASSPORT",
    "GOVERNMENT_ID",
    "DRIVERS_LICENSE",
    "TAX_ID",
    "SSN",
}
MIN_CONFIDENCE = 0.6
WINDOW_TOKENS = 254
WINDOW_STRIDE = 192
MAX_TOKENS = 256

SSN_RE = re.compile(r"(?<!\d)\d{3}-\d{2}-\d{4}(?!\d)")
EIN_RE = re.compile(r"(?<!\d)\d{2}-\d{7}(?!\d)")
IBAN_RE = re.compile(r"\b[A-Z]{2}\d{2}[A-Z0-9]{11,30}\b")
CARD_RE = re.compile(r"(?<!\d)(?:\d[ -]?){12,18}\d(?!\d)")


def model_dir() -> Path:
    override = os.environ.get("AI_EXPORT_REDACT_MODEL_DIR")
    if override:
        return Path(os.path.expandvars(os.path.expanduser(override)))
    return Path(os.environ["LOCALAPPDATA"]) / "ai-export" / "models" / "redact"


def softmax_confidence(scores: np.ndarray) -> float:
    shifted = scores - np.max(scores)
    exp = np.exp(shifted)
    return float(exp[int(np.argmax(scores))] / np.sum(exp))


def luhn(number: str) -> bool:
    digits = [int(ch) for ch in number if ch.isdigit()]
    if len(digits) < 13 or len(digits) > 19:
        return False
    total = 0
    for index, digit in enumerate(reversed(digits)):
        if index % 2:
            digit *= 2
            if digit > 9:
                digit -= 9
        total += digit
    return total % 10 == 0


def iban_valid(candidate: str) -> bool:
    compact = candidate.replace(" ", "").upper()
    if len(compact) < 15 or len(compact) > 34 or not compact[:2].isalpha():
        return False
    rearranged = compact[4:] + compact[:4]
    digits = "".join(str(int(ch, 36)) if ch.isalnum() else "" for ch in rearranged)
    return int(digits) % 97 == 1 if digits else False


def deterministic_spans(text: str) -> list[tuple[int, int, str, float]]:
    spans: list[tuple[int, int, str, float]] = []
    for match in SSN_RE.finditer(text):
        spans.append((match.start(), match.end(), "SSN", 1.0))
    for match in EIN_RE.finditer(text):
        spans.append((match.start(), match.end(), "TAX_ID", 1.0))
    for match in IBAN_RE.finditer(text):
        if iban_valid(match.group(0)):
            spans.append((match.start(), match.end(), "BANK_ACCOUNT", 1.0))
    for match in CARD_RE.finditer(text):
        if luhn(match.group(0)):
            spans.append((match.start(), match.end(), "CREDIT_CARD", 1.0))
    return spans


def decode_spans(tags: list[str], offsets: list[tuple[int, int]], scores: list[float]):
    spans: list[tuple[int, int, str, float]] = []
    label: str | None = None
    start: int | None = None
    end: int | None = None
    score = 0.0

    def close() -> None:
        nonlocal label, start, end, score
        if label and start is not None and end is not None and end > start:
            spans.append((start, end, label, score))
        label = None
        start = None
        end = None
        score = 0.0

    for tag, (begin, finish), confidence in zip(tags, offsets, scores):
        if finish <= begin:
            continue
        if tag == "O" or "-" not in tag:
            close()
            continue
        prefix, name = tag.split("-", 1)
        if prefix == "S":
            close()
            spans.append((begin, finish, name, confidence))
        elif prefix == "B":
            close()
            label, start, end, score = name, begin, finish, confidence
        elif prefix == "I":
            if label == name:
                end = finish
                score = max(score, confidence)
            else:
                close()
                label, start, end, score = name, begin, finish, confidence
        elif prefix == "E":
            if label == name:
                end = finish
                score = max(score, confidence)
                close()
            else:
                close()
                spans.append((begin, finish, name, confidence))
        else:
            close()
    close()
    return spans


def merge_spans(spans: list[tuple[int, int, str, float]]):
    ordered = sorted(spans, key=lambda item: (item[0], -(item[1] - item[0]), item[2]))
    merged: list[tuple[int, int, str, float]] = []
    for span in ordered:
        if merged and span[0] < merged[-1][1]:
            previous = merged[-1]
            if previous[2] == span[2]:
                merged[-1] = (previous[0], max(previous[1], span[1]), previous[2], max(previous[3], span[3]))
            elif span[1] - span[0] > previous[1] - previous[0]:
                merged[-1] = span
        else:
            merged.append(span)
    return merged


class Redactor:
    def __init__(self) -> None:
        root = model_dir()
        model_path = root / "redact.tflite"
        tokenizer_path = root / "tokenizer.json"
        config_path = root / "config.json"
        for path in (model_path, tokenizer_path, config_path):
            if not path.is_file():
                raise SystemExit(f"redact-session: missing {path}")
        self.tokenizer = Tokenizer.from_file(str(tokenizer_path))
        self.interpreter = Interpreter(model_path=str(model_path))
        self.interpreter.allocate_tensors()
        with config_path.open(encoding="utf-8") as handle:
            config = json.load(handle)
        self.labels = {int(key): value for key, value in config["id2label"].items()}
        self.bos = self.tokenizer.token_to_id("<s>")
        self.eos = self.tokenizer.token_to_id("</s>")
        self.pad = self.tokenizer.token_to_id("<pad>")
        self.inputs = self.interpreter.get_input_details()
        self.outputs = self.interpreter.get_output_details()

    def spans(self, text: str):
        encoding = self.tokenizer.encode(text)
        content = [
            (token_id, offset)
            for token_id, offset in zip(encoding.ids, encoding.offsets)
            if offset[1] > offset[0]
        ]
        if not content:
            return []
        spans: list[tuple[int, int, str, float]] = []
        for window_start in range(0, len(content), WINDOW_STRIDE):
            window = content[window_start : window_start + WINDOW_TOKENS]
            if not window:
                break
            ids = [self.bos] + [token_id for token_id, _ in window] + [self.eos]
            length = len(ids)
            input_ids = np.full((1, MAX_TOKENS), self.pad, dtype=np.int32)
            attention = np.zeros((1, MAX_TOKENS), dtype=np.int32)
            input_ids[0, :length] = ids
            attention[0, :length] = 1
            self.interpreter.set_tensor(self.inputs[0]["index"], input_ids)
            self.interpreter.set_tensor(self.inputs[1]["index"], attention)
            self.interpreter.invoke()
            logits = self.interpreter.get_tensor(self.outputs[0]["index"])[0]
            tags: list[str] = []
            scores: list[float] = []
            offsets: list[tuple[int, int]] = []
            for index in range(1, length - 1):
                best = int(np.argmax(logits[index]))
                tags.append(self.labels[best])
                scores.append(softmax_confidence(logits[index]))
                offsets.append(window[index - 1][1])
            spans.extend(decode_spans(tags, offsets, scores))
            if window_start + WINDOW_TOKENS >= len(content):
                break
        approved = [span for span in spans if span[2] in APPROVED and span[3] >= MIN_CONFIDENCE]
        approved.extend(deterministic_spans(text))
        return merge_spans(approved)

    def redact(self, text: str):
        spans = self.spans(text)
        counters: dict[str, int] = {}
        items = []
        pieces = []
        cursor = 0
        for start, end, label, _ in spans:
            if start < cursor:
                continue
            counters[label] = counters.get(label, 0) + 1
            placeholder = f"[{label}_{counters[label]}]"
            pieces.append(text[cursor:start])
            pieces.append(placeholder)
            cursor = end
            items.append(
                {
                    "label": label,
                    "original": text[start:end],
                    "placeholder": placeholder,
                }
            )
        pieces.append(text[cursor:])
        return {"redacted": "".join(pieces), "items": items}


def main() -> int:
    sys.stdin.reconfigure(encoding="utf-8", errors="replace")
    sys.stdout.reconfigure(encoding="utf-8")
    text = sys.stdin.read()
    redactor = Redactor()
    result = redactor.redact(text)
    json.dump(result, sys.stdout, ensure_ascii=False)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
