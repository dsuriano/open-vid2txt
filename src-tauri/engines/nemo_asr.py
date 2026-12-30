#!/usr/bin/env python3
"""NVIDIA NeMo ASR sidecar for vid2txt.

Models:
  parakeet-tdt-0.6b-v2  English, fast (NVIDIA Parakeet)
  canary-1b-v2          Multilingual + translation (NVIDIA Canary)

Requires a Python 3.12 venv with `nemo_toolkit[asr]` (see scripts/setup-nemo).
First run downloads the model from NGC/Hugging Face automatically.

Prints `[hh:mm:ss.mmm --> hh:mm:ss.mmm]` lines on stdout so the Rust backend
can compute progress exactly like it does for whisper.cpp.
"""

import argparse
import glob
import json
import os
import sys
import tempfile
import threading
import wave

# Run the rare op MPS lacks on the CPU instead of failing the job.
# Must be set before torch is imported.
os.environ.setdefault("PYTORCH_ENABLE_MPS_FALLBACK", "1")

# NeMo loads a whole file as one encoder sample; on a 16 GB GPU a
# 54-minute clip OOMs (97 GiB alloc attempt). Transcribe in chunks.
CHUNK_SECS = 300
# Chunks are transcribed one by one: NeMo's batched RNNT decode is
# slower than serial on GPU (measured 92s vs 6s for 20 min on an RTX
# 5080) while pegging utilization. transcribe_many keeps the
# batch-OOM fallback for if batching is ever re-enabled.
CHUNK_BATCH = 1

ALIASES = {
    "parakeet-tdt-0.6b-v2": ["nvidia/parakeet-tdt-0.6b-v2", "parakeet-tdt-0.6b-v2"],
    "canary-1b-v2": ["nvidia/canary-1b-v2", "canary-1b-v2"],
}


def fmt_ts(seconds: float) -> str:
    ms = int(round(seconds * 1000))
    return f"{ms // 3600000:02d}:{(ms // 60000) % 60:02d}:{(ms // 1000) % 60:02d}.{ms % 1000:03d}"


def stage(message: str) -> None:
    # Status line for the app (download, load, chunk N of M).
    print(f"@@STAGE@@ {message}", flush=True)


def prefetch_model(model_id: str) -> None:
    """Download the .nemo file up front so the app can show progress.

    from_pretrained would download silently; fetching the same file into
    the same Hugging Face cache first makes it a cache hit."""
    try:
        from huggingface_hub import get_hf_file_metadata, hf_hub_download, hf_hub_url, try_to_load_from_cache
        from huggingface_hub.constants import HF_HUB_CACHE
    except ImportError:
        return
    repo, filename = ALIASES[model_id][0], f"{model_id}.nemo"
    if isinstance(try_to_load_from_cache(repo, filename), str):
        return
    try:
        total = get_hf_file_metadata(hf_hub_url(repo, filename)).size or 0
    except Exception:  # noqa: BLE001 - offline etc.; from_pretrained reports it
        return
    blobs = os.path.join(HF_HUB_CACHE, "models--" + repo.replace("/", "--"), "blobs")
    done = threading.Event()

    def report() -> None:
        while not done.wait(1.0):
            got = sum(os.path.getsize(p) for p in glob.glob(os.path.join(blobs, "*.incomplete")) if os.path.exists(p))
            print(f"@@DOWNLOAD@@ {got} {total}", flush=True)

    print(f"@@DOWNLOAD@@ 0 {total}", flush=True)
    t = threading.Thread(target=report, daemon=True)
    t.start()
    try:
        hf_hub_download(repo, filename)
    except Exception as exc:  # noqa: BLE001 - from_pretrained retries and reports
        print(f"nemo_asr: prefetch failed: {exc}", file=sys.stderr)
    finally:
        done.set()
        t.join()


def pick_device(requested: str) -> str:
    import torch

    if requested in ("auto", "cuda") and torch.cuda.is_available():
        return "cuda"
    if requested in ("auto", "mps") and torch.backends.mps.is_available():
        return "mps"
    return "cpu"


def to_device(model, device: str):
    if device == "mps":
        import torch
        from torchmetrics import Metric

        # MPS has no float64. Canary's training-only metrics keep float64
        # state that .to() would try to move (and .float() skips them).
        for mod in model.modules():
            if isinstance(mod, Metric):
                mod.set_dtype(torch.float32)
    return model.to(device)


def load_model(model_id: str, requested_device: str):
    # NeMo 3.x: model classes live in nemo.collections.asr.models.
    # Parakeet is an RNNT/BPE transducer; Canary is an AED multitask model.
    from nemo.collections.asr.models import EncDecMultiTaskModel, EncDecRNNTBPEModel

    prefetch_model(model_id)
    stage("Loading model")
    cls = EncDecMultiTaskModel if model_id == "canary-1b-v2" else EncDecRNNTBPEModel
    last_exc = None
    for alias in ALIASES[model_id]:
        try:
            model = cls.from_pretrained(alias)
            break
        except Exception as exc:  # noqa: BLE001 - try next alias
            last_exc = exc
    else:
        raise RuntimeError(f"could not load {model_id}: {last_exc}")

    model.eval()
    device = pick_device(requested_device)
    if device != "cpu":
        try:
            model = to_device(model, device)
        except Exception as exc:  # noqa: BLE001 - GPU unusable: CPU still works
            print(f"nemo_asr: {device} failed ({exc}); using CPU", file=sys.stderr)
            device = "cpu"
            model = model.to("cpu")
    print(f"nemo_asr: using {device}", file=sys.stderr)
    return model


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", required=True, choices=list(ALIASES))
    ap.add_argument("--wav", default=None)
    ap.add_argument("--out", default=None, help="output base path, no extension")
    # Batch mode: one process, one model load, many jobs. Each --job is
    # WAV=OUT. --wav/--out is kept for single-job callers.
    ap.add_argument("--job", action="append", default=[], metavar="WAV=OUT")
    ap.add_argument("--language", default="auto")
    ap.add_argument("--translate", action="store_true")
    ap.add_argument("--formats", default="txt,vtt,srt,json")
    ap.add_argument("--word-timestamps", action="store_true")
    ap.add_argument("--device", default="auto", choices=["auto", "cuda", "mps", "cpu"])
    ap.add_argument("--threads", type=int, default=0, help="CPU threads (0 = torch default)")
    ap.add_argument("--serve", action="store_true",
                    help="load the model once, then read one JSON job per stdin line until EOF")
    args = ap.parse_args()

    jobs: list[tuple[str, str]] = []
    for spec in args.job:
        wav, sep, out = spec.rpartition("=")
        if not sep:
            ap.error(f"--job must be WAV=OUT, got {spec!r}")
        jobs.append((wav, out))
    if args.wav and args.out:
        jobs.append((args.wav, args.out))
    if not jobs and not args.serve:
        ap.error("no jobs: pass --job WAV=OUT (repeatable) or --wav/--out")

    try:
        import torch
    except ImportError:
        print("nemo_asr: torch is not installed", file=sys.stderr)
        return 2
    if args.threads > 0:
        torch.set_num_threads(args.threads)
    try:
        import nemo  # noqa: F401
    except ImportError:
        print("nemo_asr: nemo_toolkit is not installed (see scripts/setup-nemo)", file=sys.stderr)
        return 2

    # Load the model once for every job in the batch.
    model = load_model(args.model, args.device)
    print(f"nemo_asr: {args.model} loaded", file=sys.stderr)

    def transcribe_many(paths: list[str], offsets: list[float], need_ts: bool, word_ts: bool):
        """One model.transcribe call for several chunks; falls back to
        per-chunk calls on failure (e.g. GPU OOM on a small card)."""
        if len(paths) > 1:
            try:
                hyps = model.transcribe(paths, return_hypotheses=True, timestamps=need_ts)
                if isinstance(hyps, tuple):
                    hyps = hyps[0]
                if len(hyps) == len(paths):
                    return [hyp_to_text_segs(h, p, o, need_ts, word_ts) for h, p, o in zip(hyps, paths, offsets)]
            except Exception as exc:  # noqa: BLE001 - OOM etc.: retry serially
                print(f"nemo_asr: batch of {len(paths)} failed ({exc}); retrying one by one", file=sys.stderr)
        return [transcribe_one(p, o, need_ts, word_ts) for p, o in zip(paths, offsets)]

    def hyp_to_text_segs(hyp, path: str, offset: float, need_ts: bool, word_ts: bool):
        text = getattr(hyp, "text", str(hyp)).strip()
        segs: list[dict] = []
        if need_ts:
            raw_ts = getattr(hyp, "timestamp", None)
            if isinstance(raw_ts, dict):
                entries = raw_ts.get("word") if word_ts else raw_ts.get("segment")
                if isinstance(entries, list):
                    for e in entries:
                        try:
                            segs.append({
                                "start": float(e["start"]) + offset,
                                "end": float(e["end"]) + offset,
                                "text": e["word"] if args.word_timestamps else e["segment"],
                            })
                        except (KeyError, TypeError, ValueError):
                            segs = []
                            break
        if not segs:
            try:
                with wave.open(path) as w:
                    duration = w.getnframes() / float(w.getframerate())
            except Exception:  # noqa: BLE001
                duration = 0.0
            segs = [{"start": offset, "end": offset + duration, "text": text}]
        return text, segs

    def transcribe_one(path: str, offset: float, need_ts: bool, word_ts: bool):
        hyps = model.transcribe([path], return_hypotheses=True, timestamps=need_ts)
        if isinstance(hyps, tuple):
            hyps = hyps[0]
        return hyp_to_text_segs(hyps[0], path, offset, need_ts, word_ts)

    def emit(segs: list[dict]) -> None:
        # Stream progress lines as each chunk finishes; printing only
        # after the whole file left the counter frozen at 0%.
        for seg in segs:
            print(f"[{fmt_ts(seg['start'])} --> {fmt_ts(seg['end'])}]   {seg['text']}", flush=True)

    def process_job(wav_path: str, out_base: str, formats: list[str], need_ts: bool, word_ts: bool) -> None:
        segments: list[dict] = []
        texts: list[str] = []
        try:
            with wave.open(wav_path) as w:
                params = (w.getparams(), w.getnframes())
        except Exception:  # noqa: BLE001 - not a plain wav: single shot
            params = None
        stage("Transcribing")
        if params is None:
            text, segs = transcribe_one(wav_path, 0.0, need_ts, word_ts)
            texts, segments = [text], segs
            emit(segs)
        else:
            (p, nframes) = params
            chunk_frames = int(CHUNK_SECS * p.framerate)
            if nframes <= chunk_frames:
                text, segs = transcribe_one(wav_path, 0.0, need_ts, word_ts)
                texts, segments = [text], segs
                emit(segs)
            else:
                with wave.open(wav_path, "rb") as src, \
                        tempfile.TemporaryDirectory(prefix="nemo-chunks-") as tmp:
                    chunks: list[tuple[str, float]] = []
                    index = 0
                    while True:
                        data = src.readframes(chunk_frames)
                        if not data:
                            break
                        chunk_path = os.path.join(tmp, f"chunk-{index}.wav")
                        with wave.open(chunk_path, "wb") as dst:
                            dst.setparams(p)
                            dst.writeframes(data)
                        chunks.append((chunk_path, index * CHUNK_SECS))
                        index += 1
                    for i in range(0, len(chunks), CHUNK_BATCH):
                        group = chunks[i:i + CHUNK_BATCH]
                        for text, segs in transcribe_many(
                                [c for c, _ in group], [o for _, o in group], need_ts, word_ts):
                            texts.append(text)
                            segments.extend(segs)
                            emit(segs)
        text = " ".join(t for t in texts if t)
        if "txt" in formats:
            with open(f"{out_base}.txt", "w", encoding="utf-8") as f:
                f.write(text + "\n")
        if "json" in formats:
            with open(f"{out_base}.json", "w", encoding="utf-8") as f:
                json.dump({"text": text, "segments": segments}, f, indent=2, ensure_ascii=False)
        if "vtt" in formats:
            with open(f"{out_base}.vtt", "w", encoding="utf-8") as f:
                f.write("WEBVTT\n\n")
                for i, seg in enumerate(segments, 1):
                    f.write(f"{i}\n{fmt_ts(seg['start'])} --> {fmt_ts(seg['end'])}\n{seg['text']}\n\n")
        if "srt" in formats:
            with open(f"{out_base}.srt", "w", encoding="utf-8") as f:
                for i, seg in enumerate(segments, 1):
                    f.write(f"{i}\n{fmt_ts(seg['start']).replace('.', ',')} --> {fmt_ts(seg['end']).replace('.', ',')}\n{seg['text']}\n\n")

    import time

    def run_one(wav_path: str, out_base: str, formats: list[str], word_ts: bool) -> bool:
        # Timestamp decoding (alignment) is expensive; only pay for it
        # when a format actually needs segment timings.
        need_ts = word_ts or any(f in formats for f in ("vtt", "srt", "json"))
        print(f"@@JOB@@ {wav_path}", flush=True)
        started = time.monotonic()
        try:
            process_job(wav_path, out_base, formats, need_ts, word_ts)
        except Exception as exc:  # noqa: BLE001 - report and continue with other jobs
            print(f"@@FAIL@@ {out_base} {exc}", flush=True)
            print(f"nemo_asr: job {wav_path} failed: {exc}", file=sys.stderr)
            return False
        print(f"@@DONE@@ {out_base} {time.monotonic() - started:.3f}", flush=True)
        return True

    if args.serve:
        # Persistent mode: the model stays loaded between runs. The
        # host writes one JSON job per line and reads @@DONE@@/@@FAIL@@
        # markers; EOF ends the process. Cancel kills the host-side
        # child, so a cancelled run reloads on the next one.
        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            try:
                job = json.loads(line)
                formats = [f.strip() for f in str(job.get("formats", "txt")).split(",") if f.strip()]
                run_one(job["wav"], job["out"], formats, bool(job.get("word_timestamps", False)))
            except Exception as exc:  # noqa: BLE001 - bad line: report, keep serving
                print(f"nemo_asr: bad serve job {line!r}: {exc}", file=sys.stderr)
        return 0

    failures = 0
    formats = [f.strip() for f in args.formats.split(",") if f.strip()]
    for wav_path, out_base in jobs:
        if not run_one(wav_path, out_base, formats, args.word_timestamps):
            failures += 1
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
