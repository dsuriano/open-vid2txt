import { useEffect, useRef, useState, type ReactNode } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { open } from "@tauri-apps/plugin-dialog";
import { check } from "@tauri-apps/plugin-updater";
import { relaunch } from "@tauri-apps/plugin-process";
import { Settings, ModelInfo, HistoryEntry, formatDuration, languages } from "./shared";

interface Props {
  settings: Settings;
  onChange: (s: Settings) => void;
  onBack: () => void;
}

const NAV: { id: string; label: string }[] = [
  { id: "start", label: "Start" },
  { id: "model", label: "Engine" },
  { id: "outputs", label: "Outputs" },
  { id: "performance", label: "Performance" },
  { id: "models", label: "Downloads" },
  { id: "behavior", label: "Behavior" },
  { id: "history", label: "History" },
];

// One-click starting points; manual control below stays fully available.
const PRESETS = [
  { name: "Fast", desc: "Smallest model, quickest results", model_id: "tiny-q5_1", meta: "30 MB · multilingual" },
  { name: "Balanced", desc: "Good accuracy without the wait", model_id: "base-q8_0", meta: "77 MB · multilingual" },
  { name: "Best accuracy", desc: "Largest model, slowest", model_id: "large-v3-turbo", meta: "1.5 GB · multilingual" },
];

const ENGINES: { id: string; label: string; desc: string }[] = [
  { id: "whisper", label: "Whisper", desc: "CPU or GPU · many sizes, quantized · downloads a model on first use" },
  { id: "parakeet", label: "Parakeet", desc: "NVIDIA · English, very accurate · needs the NeMo runtime" },
  { id: "canary", label: "Canary", desc: "NVIDIA · multilingual · needs the NeMo runtime" },
];

function historyDate(epochSecs: string): string {
  const secs = Number(epochSecs);
  if (!Number.isFinite(secs)) return epochSecs;
  return new Date(secs * 1000).toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" });
}

function modelFamily(m: ModelInfo): string {
  if (m.engine !== "whisper") return m.engine;
  return m.id.startsWith("large-") ? m.id.split("-").slice(0, 2).join("-") : m.id.split(/[-.]/)[0];
}

/** A labelled row: text on the left, control on the right. */
function Row({ label, desc, children, nested = false }: { label: string; desc?: string; children: ReactNode; nested?: boolean }) {
  return (
    <div className={`row${nested ? " nested" : ""}`}>
      <div className="row-text">
        <span className="row-label">{label}</span>
        {desc && <span className="row-desc">{desc}</span>}
      </div>
      {children}
    </div>
  );
}

function Switch({ checked, disabled, onChange, label }: { checked: boolean; disabled?: boolean; onChange: (v: boolean) => void; label: string }) {
  return (
    <button type="button" role="switch" aria-checked={checked} aria-label={label} disabled={disabled}
      className={`switch${checked ? " on" : ""}`} onClick={() => onChange(!checked)}>
      <span className="switch-knob" />
    </button>
  );
}

export default function SettingsView({ settings, onChange, onBack }: Props) {
  const [models, setModels] = useState<ModelInfo[]>([]);
  const [downloaded, setDownloaded] = useState<Record<string, boolean>>({});
  const [history, setHistory] = useState<HistoryEntry[]>([]);
  const [toast, setToast] = useState<string | null>(null);
  const [nemo, setNemo] = useState<{ python: boolean; nemo: boolean; torch_cuda: boolean } | null>(null);
  const [cores, setCores] = useState<number | null>(null);
  const [setupMsg, setSetupMsg] = useState<string | null>(null);
  const [settingUp, setSettingUp] = useState(false);
  const [downloading, setDownloading] = useState<Record<string, boolean>>({});
  const [defaultModelsDir, setDefaultModelsDir] = useState<string | null>(null);
  const [modelFilter, setModelFilter] = useState<"all" | "downloaded">("all");
  const [saveState, setSaveState] = useState<"idle" | "saving" | "saved">("idle");
  const [activeSection, setActiveSection] = useState<string>("start");
  // Latest settings, so rapid changes don't overwrite each other.
  const latest = useRef(settings);
  latest.current = settings;
  const toastTimer = useRef<number | undefined>(undefined);
  const saveTimer = useRef<number | undefined>(undefined);
  const scrollRef = useRef<HTMLDivElement>(null);

  // Re-check what's on disk whenever the model folder changes, so the
  // dropdown and "Downloaded" badges follow the new location.
  useEffect(() => {
    setDownloaded({});
    models.filter((m) => m.engine === "whisper").forEach((m) => {
      invoke<boolean>("model_status", { id: m.id })
        .then((ok) => ok && setDownloaded((d) => ({ ...d, [m.id]: true })))
        .catch(() => undefined);
    });
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [settings.models_dir, models]);

  useEffect(() => {
    invoke<ModelInfo[]>("list_models").then(setModels).catch(() => undefined);
    invoke<HistoryEntry[]>("list_history").then(setHistory).catch(() => undefined);
    invoke<{ python: boolean; nemo: boolean; torch_cuda: boolean }>("nemo_runtime_status")
      .then(setNemo)
      .catch(() => undefined);
    invoke<{ cores: number }>("system_info")
      .then((info) => setCores(info.cores))
      .catch(() => undefined);
    invoke<string>("default_models_dir").then(setDefaultModelsDir).catch(() => undefined);
    const un = listen<{ step: string; message: string }>("nemo-setup-progress", (e) => {
      setSetupMsg(e.payload.message);
      if (e.payload.step === "done") {
        setSettingUp(false);
        invoke<{ python: boolean; nemo: boolean; torch_cuda: boolean }>("nemo_runtime_status").then(setNemo).catch(() => undefined);
      }
    });
    return () => { un.then((f) => f()); };
  }, []);

  useEffect(() => () => { window.clearTimeout(toastTimer.current); window.clearTimeout(saveTimer.current); }, []);

  // One-shot notifications for real events (downloads, updates, errors) —
  // ordinary edits use the quiet save indicator in the header instead.
  function notify(text: string, ms = 4000) {
    setToast(text);
    window.clearTimeout(toastTimer.current);
    toastTimer.current = window.setTimeout(() => setToast(null), ms);
  }

  // While a chip click is smooth-scrolling, only the clicked tab is active:
  // IO updates are held until the scroll actually ends (scrollend), so
  // passing sections don't flash the highlight as they go by.
  const scrollLock = useRef(false);
  const unlockTimer = useRef<number | undefined>(undefined);
  function scrollTo(id: string) {
    scrollLock.current = true;
    setActiveSection(id);
    document.getElementById(id)?.scrollIntoView({ behavior: "smooth", block: "start" });
    window.clearTimeout(unlockTimer.current);
    unlockTimer.current = window.setTimeout(() => { scrollLock.current = false; }, 2000); // fallback if scrollend never fires
  }

  // Highlight the tab for the section in the reading zone under the sticky
  // bar. IntersectionObserver fires on threshold crossing, so manual
  // scrollbar scrolling stays correct however long the list is.
  useEffect(() => {
    const el = scrollRef.current;
    if (!el) return;
    const unlock = () => { scrollLock.current = false; };
    el.addEventListener("scrollend", unlock);
    const targets = NAV.map((t) => document.getElementById(t.id)).filter((s): s is HTMLElement => !!s);
    const io = new IntersectionObserver(
      (entries) => {
        if (scrollLock.current) return;
        for (const e of entries) if (e.isIntersecting) setActiveSection(e.target.id);
      },
      { root: el, rootMargin: "-108px 0px -50% 0px", threshold: 0 },
    );
    targets.forEach((s) => io.observe(s));
    return () => { el.removeEventListener("scrollend", unlock); io.disconnect(); window.clearTimeout(unlockTimer.current); };
  }, []);

  // Debounced save: edits apply instantly, the disk write coalesces, so a
  // burst of keystrokes produces one quiet save instead of a toast storm.
  function scheduleSave(next: Settings) {
    setSaveState("saving");
    window.clearTimeout(saveTimer.current);
    saveTimer.current = window.setTimeout(async () => {
      try {
        await invoke("save_settings", { settings: next });
        setSaveState("saved");
      } catch {
        /* browser dev without Tauri: keep in memory */
        setSaveState("saved");
      }
    }, 350);
  }

  function updateMany(patch: Partial<Settings>) {
    const next = { ...latest.current, ...patch };
    // Switching engine without an explicit model must reset the model,
    // or the old model_id is invalid. Prefer a downloaded model of the
    // new engine; fall back to the first one (first use auto-downloads).
    if (patch.engine && patch.engine !== latest.current.engine && !("model_id" in patch)) {
      const ofEngine = models.filter((m) => m.engine === patch.engine);
      const first = ofEngine.find((m) => downloaded[m.id]) ?? ofEngine[0];
      if (first) next.model_id = first.id;
    }
    latest.current = next;
    onChange(next);
    scheduleSave(next);
  }

  const update = <K extends keyof Settings>(key: K, value: Settings[K]) =>
    updateMany({ [key]: value } as Partial<Settings>);

  async function downloadModel(id: string) {
    if (downloading[id]) return; // ignore double-clicks
    setDownloading((d) => ({ ...d, [id]: true }));
    notify(`Downloading ${id}…`);
    try {
      await invoke("download_model", { id });
      setDownloaded((d) => ({ ...d, [id]: true }));
      notify(`${id} ready`);
    } catch (e) {
      notify(String(e), 6000);
    } finally {
      setDownloading((d) => ({ ...d, [id]: false }));
    }
  }

  async function checkUpdate() {
    try {
      const update = await check();
      if (!update) {
        notify("You're on the latest version");
        return;
      }
      notify(`Update ${update.version} available — downloading…`);
      await update.downloadAndInstall();
      notify("Update installed — relaunching…");
      await relaunch();
    } catch (e) {
      notify(`Update check failed: ${String(e)}`, 6000);
    }
  }

  const selectedModel = models.find((m) => m.id === settings.model_id);
  const enOnly = selectedModel?.languages === "en";
  const selectedDownloaded = selectedModel ? !!downloaded[selectedModel.id] : false;
  const selectedEngine = ENGINES.find((e) => e.id === settings.engine);

  const pickFolder = async (key: "output_dir" | "models_dir") => {
    // Model folder: start at the current folder, or the default app
    // data folder when none has been chosen yet.
    const defaultPath = key === "models_dir" ? (settings.models_dir ?? defaultModelsDir ?? undefined) : undefined;
    const picked = await open({ directory: true, multiple: false, defaultPath });
    if (picked) update(key, picked as string);
  };

  const folderField = (label: string, desc: string, value: string | null, def: string, key: "output_dir" | "models_dir", openCommand?: string) => (
    <div className="folder">
      <div className="row-text">
        <span className="row-label">{label}</span>
        <span className="row-desc">{desc}</span>
      </div>
      <div className="folder-value" title={value ?? def}>{value ?? def}</div>
      <div className="folder-actions">
        {openCommand && (
          <button className="btn ghost" onClick={async () => { try { await invoke(openCommand); } catch (e) { notify(String(e), 6000); } }}>Open folder</button>
        )}
        <button className="btn ghost" onClick={() => pickFolder(key)}>Browse…</button>
        {value && <button className="btn ghost" onClick={() => update(key, null)}>Reset</button>}
      </div>
    </div>
  );

  // Group models by family, preserving catalog order.
  const families = new Map<string, ModelInfo[]>();
  for (const m of models) {
    if (modelFilter === "downloaded" && m.engine === "whisper" && !downloaded[m.id]) continue;
    const f = modelFamily(m);
    if (!families.has(f)) families.set(f, []);
    families.get(f)!.push(m);
  }

  return (
    <div className="settings" ref={scrollRef}>
      {/* Sticky: Back stays one tap away however far down the page you scroll. */}
      <div className="settings-top">
        <header className="settings-header">
          <button className="back-btn" onClick={onBack} aria-label="Back" title="Back">
            <svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M19 12H5" /><path d="m11 18-6-6 6-6" /></svg>
          </button>
          <h2>Settings</h2>
          <span className="save-state" role="status" aria-live="polite">
            {saveState === "saving" ? "Saving…" : saveState === "saved" ? "Saved" : ""}
          </span>
        </header>
        <nav className="settings-nav" aria-label="Settings sections">
          {NAV.map((t) => (
            <button key={t.id} type="button" aria-current={activeSection === t.id ? "true" : undefined}
              className={activeSection === t.id ? "active" : undefined} onClick={() => scrollTo(t.id)}>{t.label}</button>
          ))}
        </nav>
      </div>
      {toast && <div className="toast" role="status">{toast}</div>}
      {setupMsg && <p className="settings-msg">{setupMsg}</p>}

      <section id="start" className="panel">
        <h3>Start here</h3>
        <p className="section-desc">Pick a starting point — everything below stays editable.</p>
        <div className="preset-list">
          {PRESETS.map((p) => (
            <button key={p.name} type="button" aria-pressed={settings.model_id === p.model_id && settings.engine === "whisper"}
              className={`preset${settings.model_id === p.model_id && settings.engine === "whisper" ? " active" : ""}`}
              onClick={() => updateMany({ engine: "whisper", model_id: p.model_id, gpu: true, threads: cores ?? latest.current.threads })}>
              <span className="preset-text">
                <strong>{p.name}</strong>
                <span className="preset-desc">{p.desc}</span>
              </span>
              <span className="preset-meta">{p.meta}</span>
              <span className="preset-check" aria-hidden="true">{settings.model_id === p.model_id && settings.engine === "whisper" ? "✓" : ""}</span>
            </button>
          ))}
        </div>
      </section>

      <section id="model" className="panel">
        <h3>Engine &amp; model</h3>
        <div className="segmented" role="group" aria-label="Engine">
          {ENGINES.map((e) => (
            <button key={e.id} type="button" aria-pressed={settings.engine === e.id}
              className={settings.engine === e.id ? "seg active" : "seg"} onClick={() => update("engine", e.id)}>
              {e.label}
            </button>
          ))}
        </div>
        {selectedEngine && <p className="section-desc">{selectedEngine.desc}</p>}
        <label className="field">
          <span className="row-label">Model</span>
          <select value={settings.model_id} disabled={!models.length} onChange={(e) => update("model_id", e.target.value)}>
            {(() => {
              const ofEngine = models.filter((m) => m.engine === settings.engine);
              // Only downloaded models are selectable (NVIDIA models
              // fetch on first use, so they always show). Keep the
              // currently selected model visible even if it is not
              // downloaded yet, e.g. right after picking a preset.
              const shown = settings.engine === "whisper"
                ? ofEngine.filter((m) => downloaded[m.id] || m.id === settings.model_id)
                : ofEngine;
              if (settings.engine === "whisper" && shown.length === 0) {
                return <option value="" disabled>No models downloaded yet — download one in Downloads</option>;
              }
              return shown.map((m) => (
                <option key={m.id} value={m.id}>{m.name}{m.quantized ? " · quantized" : ""}{settings.engine === "whisper" && !downloaded[m.id] ? " (not downloaded)" : ""}</option>
              ));
            })()}
          </select>
        </label>
        {selectedModel && (
          <p className="section-desc">
            {selectedModel.name} · {selectedModel.size_mb} MB download · ~{selectedModel.ram_mb} MB RAM · {selectedModel.languages === "en" ? "English only" : "multilingual"}
            {settings.engine === "whisper" && !selectedDownloaded && (
              <> · not downloaded yet <button type="button" className="btn small" disabled={!!downloading[selectedModel.id]} onClick={() => downloadModel(selectedModel.id)}>{downloading[selectedModel.id] ? "Downloading…" : "Download"}</button></>
            )}
          </p>
        )}
        <label className="field">
          <span className="row-label">Language</span>
          <select value={settings.language} onChange={(e) => update("language", e.target.value)}>
            {languages.map((l) => <option key={l.code} value={l.code}>{l.label}</option>)}
          </select>
        </label>
        {enOnly && settings.language !== "en" && settings.language !== "auto" && (
          <p className="notice">This model is English-only — pick a multilingual model for other languages.</p>
        )}
      </section>

      <section id="outputs" className="panel">
        <h3>Outputs</h3>
        <p className="section-desc">Files written for each transcription. Keep at least one on.</p>
        <Row label=".txt" desc="Plain text transcript">
          <Switch checked={settings.output_txt} label=".txt output" onChange={(v) => update("output_txt", v)} />
        </Row>
        <Row label=".srt" desc="Caption file with timings">
          <Switch checked={settings.output_srt} label=".srt output" onChange={(v) => update("output_srt", v)} />
        </Row>
        <Row label=".vtt" desc="Web captions (WebVTT)">
          <Switch checked={settings.output_vtt} label=".vtt output" onChange={(v) => update("output_vtt", v)} />
        </Row>
        <Row label=".json" desc="Metadata and segments">
          <Switch checked={settings.output_json} label=".json output" onChange={(v) => update("output_json", v)} />
        </Row>
        <Row label="Word timestamps" desc={settings.output_json ? "Timing offsets per word in the .json" : "Needs .json — turning this on enables .json"} nested>
          <Switch checked={settings.word_timestamps} label="Word timestamps"
            onChange={(v) => v ? updateMany({ word_timestamps: true, output_json: true }) : update("word_timestamps", false)} />
        </Row>
        {folderField("Output folder", "Where transcription files are written", settings.output_dir, "Beside the source file", "output_dir")}
      </section>

      <section id="performance" className="panel">
        <h3>Performance</h3>
        <Row label="Threads" desc={cores !== null ? `This machine has ${cores} cores — ${Math.min(cores, 32)} is usually fastest` : "CPU threads used for transcription"}>
          <span className="number-wrap">
            <input type="number" min={1} max={32} value={settings.threads}
              onChange={(e) => { const n = Number(e.target.value); if (Number.isFinite(n)) update("threads", Math.min(32, Math.max(1, n))); }} />
            {cores !== null && settings.threads !== Math.min(cores, 32) && (
              <button type="button" className="btn ghost small" onClick={() => update("threads", Math.min(cores, 32))}>Use {Math.min(cores, 32)}</button>
            )}
          </span>
        </Row>
        {settings.engine !== "whisper" ? (
          <Row label="Processors" desc="Parallel workers for NVIDIA models">
            <input type="number" min={1} max={8} value={settings.processors}
              onChange={(e) => { const n = Number(e.target.value); if (Number.isFinite(n)) update("processors", Math.min(8, Math.max(1, n))); }} />
          </Row>
        ) : (
          <Row label="Processors" desc="Fixed at 1 for Whisper — parallel mode reports progress in bursts (stuck at ~50%, then jumps to 100%)">
            <span className="static-value">1</span>
          </Row>
        )}
        <Row label="Prefer GPU" desc="Use the GPU when the build supports it">
          <Switch checked={settings.gpu} label="Prefer GPU" onChange={(v) => update("gpu", v)} />
        </Row>
        <Row label="Translate to English" desc={settings.engine === "whisper" ? "Transcribe in English, whatever the source language" : "Whisper only"}>
          <Switch checked={settings.translate} disabled={settings.engine !== "whisper"} label="Translate to English" onChange={(v) => update("translate", v)} />
        </Row>
        <label className="field stack">
          <span className="row-label">Initial prompt</span>
          <span className="row-desc">Optional context to steer the model (names, jargon, topic)</span>
          <input type="text" value={settings.initial_prompt} onChange={(e) => update("initial_prompt", e.target.value)} placeholder="Optional context for the model" />
        </label>
      </section>

      <section id="models" className="panel">
        <h3>Model library</h3>
        <p className="section-desc">Download, switch, and remove models here. The Engine tab sets which one transcriptions use.</p>
        {nemo?.nemo ? (
          <p className="status-line ok"><span className="dot" aria-hidden="true" />NeMo runtime ready{nemo.torch_cuda ? " with CUDA" : ""} — NVIDIA models download on first use.</p>
        ) : (
          <div className="nemo-card">
            <p className="row-desc">NVIDIA models need the NeMo runtime (a few GB, downloaded once).</p>
            <button className="btn" disabled={settingUp} onClick={async () => {
              setSettingUp(true);
              setSetupMsg("Installing NeMo runtime — first run downloads a few GB, please wait…");
              try {
                await invoke("ensure_nemo_runtime");
              } catch (e) {
                setSetupMsg(String(e));
                setSettingUp(false);
              }
            }}>{settingUp ? "Installing…" : "Install NeMo runtime"}</button>
          </div>
        )}
        {folderField("Model folder", "Models download here on first use. Moving the folder does not move existing downloads.", settings.models_dir, defaultModelsDir ?? "Default: app data", "models_dir", "open_models_dir")}
        <div className="segmented small" role="group" aria-label="Model filter">
          <button type="button" aria-pressed={modelFilter === "all"} className={modelFilter === "all" ? "seg active" : "seg"} onClick={() => setModelFilter("all")}>All models</button>
          <button type="button" aria-pressed={modelFilter === "downloaded"} className={modelFilter === "downloaded" ? "seg active" : "seg"} onClick={() => setModelFilter("downloaded")}>Downloaded</button>
        </div>
        {families.size === 0 && <p className="section-desc">No downloaded models yet.</p>}
        {[...families.entries()].map(([family, group]) => (
          <div key={family} className="model-group">
            <h4>{family === "parakeet" || family === "canary" ? "NVIDIA" : `${family.charAt(0).toUpperCase() + family.slice(1)} Whisper`}</h4>
            {group.map((m) => {
              const inUse = settings.model_id === m.id && settings.engine === m.engine;
              return (
                <div className="model-row" key={m.id}>
                  <span className="model-info">
                    <strong>{m.name}</strong>
                    <span className="model-meta">{m.size_mb} MB · ~{m.ram_mb} MB RAM · {m.languages === "en" ? "English only" : "multilingual"}{m.quantized ? " · quantized" : ""}</span>
                  </span>
                  <span className="model-actions">
                    {m.engine === "whisper" && !downloaded[m.id] && (
                      <button className="btn small" disabled={!!downloading[m.id]} onClick={() => downloadModel(m.id)}>
                        {downloading[m.id] ? "Downloading…" : "Download"}
                      </button>
                    )}
                    {m.engine === "whisper" && downloaded[m.id] && !inUse && (
                      <button className="btn small" onClick={() => updateMany({ engine: "whisper", model_id: m.id })}>Use</button>
                    )}
                    {m.engine !== "whisper" && !inUse && (
                      <button className="btn small" onClick={() => updateMany({ engine: m.engine, model_id: m.id })}>Use</button>
                    )}
                    {inUse && <span className="badge">In use</span>}
                    {m.engine === "whisper" && downloaded[m.id] && (
                      <button className="btn small danger" onClick={async () => {
                        if (!window.confirm(`Remove ${m.name}? You can re-download it anytime.`)) return;
                        try {
                          await invoke("delete_model", { id: m.id });
                          setDownloaded((d) => ({ ...d, [m.id]: false }));
                          // If the deleted model was selected, reselect the
                          // first downloaded model of the current engine.
                          if (settings.model_id === m.id) {
                            const rest = models.filter((x) => x.engine === settings.engine && x.id !== m.id && downloaded[x.id]);
                            const fallback = rest[0] ?? models.find((x) => x.engine === settings.engine);
                            if (fallback) update("model_id", fallback.id);
                          }
                        } catch (e) {
                          notify(String(e), 6000);
                        }
                      }}>Delete</button>
                    )}
                  </span>
                </div>
              );
            })}
          </div>
        ))}
      </section>

      <section id="behavior" className="panel">
        <h3>Behavior &amp; updates</h3>
        <Row label="Overwrite existing outputs" desc="Replace files from a previous run instead of keeping both">
          <Switch checked={settings.overwrite} label="Overwrite existing outputs" onChange={(v) => update("overwrite", v)} />
        </Row>
        <Row label="Keep temporary .wav files" desc="Keep the extracted audio after transcription (useful for debugging)">
          <Switch checked={settings.keep_temp} label="Keep temporary .wav files" onChange={(v) => update("keep_temp", v)} />
        </Row>
        <Row label="Check for updates on launch" desc="Look for a newer version when the app starts">
          <Switch checked={settings.auto_update} label="Check for updates on launch" onChange={(v) => update("auto_update", v)} />
        </Row>
        <Row label="Update now" desc="Check for a newer version right away">
          <button className="btn" onClick={checkUpdate}>Check now</button>
        </Row>
      </section>

      <section id="history" className="panel">
        <h3>History</h3>
        <Row label="Record history" desc="When off, new transcriptions aren't recorded. Existing history stays until you clear it.">
          <Switch checked={settings.history_enabled} label="Record history" onChange={(v) => update("history_enabled", v)} />
        </Row>
        {history.length === 0 ? (
          <p className="section-desc">{settings.history_enabled ? "No transcriptions yet." : "History is off."}</p>
        ) : (
          <>
            <div className="history-list">
            {history.map((h, i) => (
              <div className="history-item" key={i} title={h.path}>
                <span className="history-top">
                  <span className={`history-status ${h.status === "done" ? "ok" : "bad"}`} aria-hidden="true">{h.status === "done" ? "✓" : "✗"}</span>
                  <span className="history-name">{h.path.split(/[\\/]/).pop() ?? h.path}</span>
                </span>
                <span className="history-meta">{h.status}{h.duration_secs != null ? ` · ${formatDuration(h.duration_secs)}` : ""} · {h.model_id} · {h.language} · {historyDate(h.finished_at)}{h.outputs.length ? ` · ${h.outputs.length} output${h.outputs.length > 1 ? "s" : ""}` : ""}</span>
              </div>
            ))}
            </div>
            <button className="btn danger" onClick={async () => {
              if (!window.confirm("Clear all history? This cannot be undone.")) return;
              await invoke("clear_history");
              setHistory([]);
            }}>Clear history</button>
          </>
        )}
      </section>
    </div>
  );
}
