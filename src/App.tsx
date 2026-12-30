import { useCallback, useEffect, useRef, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { getCurrentWindow } from "@tauri-apps/api/window";
import { open } from "@tauri-apps/plugin-dialog";
import { Settings, JobResult, defaultSettings, fileTypes, formatDuration, isValidFile } from "./shared";
import SettingsView from "./SettingsView";

const statuses = [
  { name: "READY", msg: "Drag & drop video file to start", color: "#CE4A1D" },
  { name: "PROCESSING", msg: "Processing video", color: "#055886" },
  { name: "EXTRACTING", msg: "Extracting audio", color: "#057786" },
  { name: "TRANSCRIBING", msg: "Transcribing audio", color: "#05867E" },
  { name: "COMPLETE", msg: "Complete", color: "#05865C" },
];

export default function App() {
  const [view, setView] = useState<"main" | "settings">("main");
  const [settings, setSettings] = useState<Settings>(defaultSettings);
  const [statusIdx, setStatusIdx] = useState(0);
  const [progress, setProgress] = useState(0);
  const [queue, setQueue] = useState<JobResult[]>([]);
  const [error, setError] = useState<string | null>(null);
  const [statusDetail, setStatusDetail] = useState<string | null>(null);
  const current = statuses[statusIdx];
  // 0 = READY, 1..3 = in progress, 4 = COMPLETE (not busy: hide Cancel).
  const busy = statusIdx > 0 && statusIdx < 4;

  useEffect(() => {
    // Square by default: 516x516 with equal min/max bounds in tauri.conf.json.
    invoke<Settings>("get_settings")
      .then(setSettings)
      .catch(() => setSettings(defaultSettings));
    const un1 = listen<{ path: string; progress: number }>("transcribe-progress", (e) => {
      setProgress(e.payload.progress);
      setStatusIdx(3);
    });
    const un2 = listen<{ path: string }>("job-start", () => setStatusIdx(2));
    const un3 = listen<{ step: string; message: string }>("nemo-setup-progress", (e) => {
      setStatusDetail(e.payload.step === "done" ? null : e.payload.message);
    });
    // NeMo download / model load / transcribing: otherwise the bar sat
    // on "Extracting audio" through a multi-GB first-use download.
    const un4 = listen<{ message: string }>("transcribe-stage", (e) => {
      setStatusDetail(e.payload.message);
      setStatusIdx(3);
    });
    return () => { [un1, un2, un3, un4].forEach((u) => u.then((f) => f())); };
  }, []);

  const runBatch = useCallback(
    async (paths: string[]) => {
      const valid = paths.filter(isValidFile);
      if (!valid.length) {
        setError("Not a valid file type");
        return;
      }
      setError(null);
      setQueue([]);
      setProgress(0);
      setStatusIdx(1);
      setStatusDetail(null);
      try {
        const results = await invoke<JobResult[]>("transcribe_batch", { files: valid, settings });
        setStatusDetail(null);
        setQueue(results);
        const failed = results.find((r) => r.status === "error");
        if (failed || results.some((r) => r.status === "cancelled")) {
          // A cancel is the user's choice, not an error; the results bar
          // still marks those files "— cancelled".
          setError(failed ? failed.error ?? "Transcription failed" : null);
          setStatusIdx(0);
        } else {
          setStatusIdx(4);
          setProgress(100);
          setTimeout(() => setStatusIdx(0), 2500);
        }
      } catch (e) {
        setStatusDetail(null);
        setError(String(e));
        setStatusIdx(0);
      }
    },
    [settings]
  );

  // Register once, always calling the latest runBatch. Re-registering on
  // every settings change leaked listeners (cleanup ran before the
  // promise resolved), so one drop ran several stale batches.
  const runBatchRef = useRef(runBatch);
  runBatchRef.current = runBatch;
  useEffect(() => {
    // Tauri drag & drop: real file paths, not browser File objects.
    let cancelled = false;
    let unlisten: (() => void) | undefined;
    getCurrentWindow()
      .onDragDropEvent((e) => {
        if (e.payload.type === "drop") runBatchRef.current(e.payload.paths);
      })
      .then((f) => { if (cancelled) f(); else unlisten = f; })
      .catch(() => undefined);
    return () => { cancelled = true; unlisten?.(); };
  }, []);

  async function browse() {
    if (busy) return; // don't open a second batch mid-transcription
    const selected = await open({
      multiple: true,
      filters: [{ name: "Video & Audio", extensions: fileTypes }],
    });
    if (selected) runBatch(Array.isArray(selected) ? selected : [selected]);
  }

  if (view === "settings") {
    return (
      <div className="App">
        <SettingsView settings={settings} onChange={setSettings} onBack={() => setView("main")} />
      </div>
    );
  }

  return (
    <div className="App main-bg">
      <button className="gear-btn" onClick={() => setView("settings")} aria-label="Settings" title="Settings">
        <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
          <path d="M12.22 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.73l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.73.73l-.22.38a2 2 0 0 0 .73 2.73l.15.1a2 2 0 0 1 1 1.72v.51a2 2 0 0 1-1 1.74l-.15.09a2 2 0 0 0-.73 2.73l.22.38a2 2 0 0 0 2.73.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.73V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.73l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.73-.73l.22-.39a2 2 0 0 0-.73-2.73l-.15-.08a2 2 0 0 1-1-1.74v-.5a2 2 0 0 1 1-1.74l.15-.09a2 2 0 0 0 .73-2.73l-.22-.38a2 2 0 0 0-2.73-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.73V4a2 2 0 0 0-2-2z" />
          <circle cx="12" cy="12" r="3" />
        </svg>
      </button>
      <div className="computer-screen">
        {current.name === "READY" && <div className="logo"></div>}
        {["PROCESSING", "EXTRACTING", "TRANSCRIBING"].includes(current.name) && (
          <div className={`loader ${current.name}`}>
            <div className="progressCount">{current.name === "TRANSCRIBING" ? ` ${progress}%` : ""}</div>
          </div>
        )}
        {current.name === "COMPLETE" && (
          <svg className="checkmark" viewBox="0 0 52 52">
            <circle className="checkmark__circle" cx="26" cy="26" r="25" fill="none" />
            <path className="checkmark__check" fill="none" d="M14.1 27.2l7.1 7.2 16.7-16.8" />
          </svg>
        )}
      </div>
      {busy && (
        <button className="cancel-btn" onClick={() => invoke("cancel_transcription")}>Cancel</button>
      )}
      {error && <p style={{ color: "#ff9a8a", fontSize: 14 }}>{error}</p>}
      <div className="bottom-stack">
        {queue.length > 0 && (
          <div className="results-bar">
            <ul className="results-list">
              {queue.map((q) => (
                <li key={q.path} title={q.path} className={q.status === "done" ? "" : "failed"}>
                  <span className="results-mark">{q.status === "done" ? "✓" : "✗"}</span>
                  <span className="results-name">{q.path.split(/[\\/]/).pop()}</span>
                  <span className="results-status">{q.status === "done" && q.duration_secs != null ? formatDuration(q.duration_secs) : `— ${q.status}`}</span>
                </li>
              ))}
            </ul>
            <button className="results-clear" onClick={() => setQueue([])} aria-label="Clear results">Clear</button>
          </div>
        )}
        <div className="status-msg" style={{ backgroundColor: current.color }}>
          {statusDetail ?? current.msg}
        </div>
      </div>
      <div className="dropzone" onClick={browse} role="button" aria-disabled={busy}>
        <div style={{ display: "none" }} />
      </div>
    </div>
  );
}
