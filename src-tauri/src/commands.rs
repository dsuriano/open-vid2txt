//! vid2txt backend: settings, model catalog, batch transcription, history.
//!
//! Engines: Whisper runs via the whisper.cpp CLI sidecar (CPU or GPU build,
//! quantized ggml models). NVIDIA Parakeet / Canary run via a NeMo/Python
//! sidecar whose runtime self-installs on first use (see `ensure_nemo_runtime`).

use serde::{Deserialize, Serialize};
#[cfg(windows)]
use std::os::windows::process::CommandExt;
#[cfg(unix)]
use std::os::unix::process::CommandExt as _;
use std::ffi::OsStr;
use std::fs;
use std::io::{BufRead, BufReader, Read, Seek, SeekFrom, Write};
use std::path::PathBuf;
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use tauri::{AppHandle, Emitter, Manager};

static CANCELLED: AtomicBool = AtomicBool::new(false);
static CURRENT_PID: Mutex<Option<u32>> = Mutex::new(None);

/// Persistent NeMo sidecar (`--serve`): the model loads once and
/// stays loaded between runs. Reused when model/device/threads
/// match; respawned when they change, on cancel, or on app exit.
struct NemoDaemon {
    child: Child,
    stdin: ChildStdin,
    stdout: ChildStdout,
    stderr_tail: Arc<Mutex<Vec<String>>>,
    model_id: String,
    device: String,
    threads: u32,
}
static NEMO_DAEMON: Mutex<Option<NemoDaemon>> = Mutex::new(None);

pub fn kill_nemo_daemon() {
    if let Ok(mut guard) = NEMO_DAEMON.lock() {
        if let Some(mut daemon) = guard.take() {
            let _ = daemon.child.kill();
        }
    }
}

fn spawn_nemo_daemon(app: &AppHandle, settings: &Settings, script: &PathBuf, device: &str) -> Result<NemoDaemon, String> {
    let mut child = cmd(nemo_python(Some(app)))
        .args([
            script.to_string_lossy().into_owned(),
            "--serve".into(),
            "--model".into(), settings.model_id.clone(),
            "--device".into(), device.to_string(),
            "--threads".into(), settings.threads.to_string(),
        ])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| e.to_string())?;
    let stderr_tail: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
    let mut stderr = child.stderr.take().unwrap();
    let tail = stderr_tail.clone();
    std::thread::spawn(move || {
        for line in BufReader::new(&mut stderr).lines().flatten() {
            let mut t = tail.lock().unwrap();
            t.push(line);
            if t.len() > 20 { t.remove(0); }
        }
    });
    let stdin = child.stdin.take().unwrap();
    let stdout = child.stdout.take().unwrap();
    Ok(NemoDaemon {
        child,
        stdin,
        stdout,
        stderr_tail,
        model_id: settings.model_id.clone(),
        device: device.to_string(),
        threads: settings.threads,
    })
}

/// Spawn a child without flashing a console window on Windows. The app
/// runs with the windows subsystem, so console children (python, curl,
/// ffmpeg, whisper-cli) would otherwise pop a black window open and
/// closed — e.g. on every Settings click via the python probes.
fn cmd<P: AsRef<OsStr>>(prog: P) -> Command {
    let mut c = Command::new(prog);
    #[cfg(windows)]
    c.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
    // Each sidecar gets its own process group so cancel can kill the
    // whole tree: NeMo/torch fork workers that inherit stdout/stderr —
    // killing only the parent left orphans holding the pipes, which
    // blocked the reader threads and made Cancel look unresponsive.
    #[cfg(unix)]
    c.process_group(0);
    c
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Settings {
    pub engine: String, // "whisper" | "parakeet" | "canary"
    pub model_id: String,
    pub language: String, // "auto" or a Whisper language code
    pub threads: u32,
    pub processors: u32,
    pub gpu: bool,
    pub translate: bool,
    pub initial_prompt: String,
    pub output_txt: bool,
    pub output_vtt: bool,
    pub output_srt: bool,
    pub output_json: bool,
    pub word_timestamps: bool,
    pub output_dir: Option<String>, // None = beside the source file
    #[serde(default)] // older settings files predate this field
    pub models_dir: Option<String>, // None = app data models folder
    pub overwrite: bool,
    pub keep_temp: bool,
    pub auto_update: bool,
    #[serde(default = "default_true")] // older settings files predate this field
    pub history_enabled: bool,
}

fn default_true() -> bool { true }

impl Default for Settings {
    fn default() -> Self {
        Self {
            engine: "whisper".into(),
            // q8_0: identical output, faster load/decode than f32 on GPU
            // (verified on JFK wav, 0.59s vs 0.74s).
            model_id: "base.en-q8_0".into(),
            language: "en".into(),
            threads: 4,
            processors: 1,
            gpu: true,
            translate: false,
            initial_prompt: String::new(),
            output_txt: true,
            output_vtt: true,
            output_srt: true,
            output_json: false,
            word_timestamps: false,
            output_dir: None,
            models_dir: None,
            overwrite: false,
            keep_temp: false,
            auto_update: true,
            history_enabled: true,
        }
    }
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct ModelInfo {
    pub id: String,
    pub engine: String,
    pub name: String,
    pub size_mb: u32,
    pub ram_mb: u32,
    pub languages: String, // "en" or "multilingual"
    pub quantized: bool,
    pub available: bool, // false = runtime not bundled yet (NVIDIA models)
    pub url: Option<String>,
    pub sha256: Option<String>,
}

fn whisper_model(id: &str, name: &str, size_mb: u32, ram_mb: u32, en_only: bool, quantized: bool) -> ModelInfo {
    // sha256 verified against fresh Hugging Face downloads (2026-12-30);
    // other models stay None until their files are verified the same way.
    let sha256 = match id {
        "tiny" => Some("be07e048e1e599ad46341c8d2a135645097a538221678b7acdd1b1919c6e1b21".to_string()),
        "base.en" => Some("a03779c86df3323075f5e796cb2ce5029f00ec8869eee3fdfb897afe36c6d002".to_string()),
        _ => None,
    };
    ModelInfo {
        id: id.into(),
        engine: "whisper".into(),
        name: name.into(),
        size_mb,
        ram_mb,
        languages: if en_only { "en".into() } else { "multilingual".into() },
        quantized,
        available: true,
        url: Some(format!("https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-{id}.bin")),
        sha256,
    }
}

pub fn catalog() -> Vec<ModelInfo> {
    // Synced with the current ggerganov/whisper.cpp Hugging Face repo
    // (2026-12-30). Sizes measured from the actual files.
    vec![
        whisper_model("tiny", "Whisper Tiny", 75, 390, false, false),
        whisper_model("tiny-q5_1", "Whisper Tiny Q5_1", 30, 390, false, true),
        whisper_model("tiny-q8_0", "Whisper Tiny Q8_0", 41, 390, false, true),
        whisper_model("tiny.en", "Whisper Tiny (English)", 75, 390, true, false),
        whisper_model("tiny.en-q5_1", "Whisper Tiny (English) Q5_1", 30, 390, true, true),
        whisper_model("tiny.en-q8_0", "Whisper Tiny (English) Q8_0", 41, 390, true, true),
        whisper_model("base", "Whisper Base", 142, 500, false, false),
        whisper_model("base-q5_1", "Whisper Base Q5_1", 56, 500, false, true),
        whisper_model("base-q8_0", "Whisper Base Q8_0", 77, 500, false, true),
        whisper_model("base.en", "Whisper Base (English)", 142, 500, true, false),
        whisper_model("base.en-q5_1", "Whisper Base (English) Q5_1", 56, 500, true, true),
        whisper_model("base.en-q8_0", "Whisper Base (English) Q8_0", 77, 500, true, true),
        whisper_model("small", "Whisper Small", 466, 1000, false, false),
        whisper_model("small-q5_1", "Whisper Small Q5_1", 181, 1000, false, true),
        whisper_model("small-q8_0", "Whisper Small Q8_0", 252, 1000, false, true),
        whisper_model("small.en", "Whisper Small (English)", 466, 1000, true, false),
        whisper_model("small.en-q5_1", "Whisper Small (English) Q5_1", 181, 1000, true, true),
        whisper_model("small.en-q8_0", "Whisper Small (English) Q8_0", 252, 1000, true, true),
        whisper_model("medium", "Whisper Medium", 1500, 2600, false, false),
        whisper_model("medium-q5_0", "Whisper Medium Q5_0", 930, 2600, false, true),
        whisper_model("medium-q8_0", "Whisper Medium Q8_0", 785, 2600, false, true),
        whisper_model("medium.en", "Whisper Medium (English)", 1500, 2600, true, false),
        whisper_model("medium.en-q5_0", "Whisper Medium (English) Q5_0", 514, 2600, true, true),
        whisper_model("medium.en-q8_0", "Whisper Medium (English) Q8_0", 785, 2600, true, true),
        whisper_model("large-v1", "Whisper Large v1", 2900, 4700, false, false),
        whisper_model("large-v2", "Whisper Large v2", 2951, 4700, false, false),
        whisper_model("large-v2-q5_0", "Whisper Large v2 Q5_0", 1030, 4700, false, true),
        whisper_model("large-v2-q8_0", "Whisper Large v2 Q8_0", 1579, 4700, false, true),
        whisper_model("large-v3", "Whisper Large v3", 2900, 4700, false, false),
        whisper_model("large-v3-q5_0", "Whisper Large v3 Q5_0", 1031, 4700, false, true),
        whisper_model("large-v3-turbo", "Whisper Large v3 Turbo", 1500, 2600, false, false),
        whisper_model("large-v3-turbo-q5_0", "Whisper Large v3 Turbo Q5_0", 930, 2600, false, true),
        whisper_model("large-v3-turbo-q8_0", "Whisper Large v3 Turbo Q8_0", 833, 2600, false, true),
        // NVIDIA NeMo — runs via engines/nemo_asr.py; the Python runtime
        // self-installs on first use (see ensure_nemo_runtime).
        ModelInfo {
            id: "parakeet-tdt-0.6b-v2".into(), engine: "parakeet".into(),
            name: "NVIDIA Parakeet TDT 0.6B v2".into(), size_mb: 2472, ram_mb: 2000,
            languages: "en".into(), quantized: false, available: true, url: None, sha256: None,
        },
        ModelInfo {
            id: "canary-1b-v2".into(), engine: "canary".into(),
            name: "NVIDIA Canary 1B v2".into(), size_mb: 6359, ram_mb: 4000,
            languages: "multilingual".into(), quantized: false, available: true, url: None, sha256: None,
        },
    ]
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct HistoryEntry {
    pub path: String,
    pub engine: String,
    pub model_id: String,
    pub language: String,
    pub status: String, // done | error | cancelled
    pub finished_at: String,
    pub outputs: Vec<String>,
    #[serde(default)] // history files saved before durations were recorded
    pub duration_secs: Option<f64>,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct JobResult {
    pub path: String,
    pub status: String,
    pub error: Option<String>,
    pub outputs: Vec<String>,
    /// Seconds spent on this file (extraction + transcription + output
    /// writing); None if the file was skipped before it started.
    pub duration_secs: Option<f64>,
}

fn data_dir(app: &AppHandle) -> Result<PathBuf, String> {
    app.path().app_data_dir().map_err(|e| e.to_string())
}
fn settings_path(app: &AppHandle) -> Result<PathBuf, String> {
    Ok(data_dir(app)?.join("settings.json"))
}
fn history_path(app: &AppHandle) -> Result<PathBuf, String> {
    Ok(data_dir(app)?.join("history.json"))
}
fn models_dir(app: &AppHandle, settings: &Settings) -> Result<PathBuf, String> {
    if let Some(d) = &settings.models_dir {
        return Ok(PathBuf::from(d));
    }
    Ok(data_dir(app)?.join("models"))
}

/// Resolve the models folder from the saved settings (for commands
/// that don't receive Settings directly).
fn stored_models_dir(app: &AppHandle) -> Result<PathBuf, String> {
    let s = load_settings(&settings_path(app)?);
    models_dir(app, &s)
}

fn load_settings(path: &PathBuf) -> Settings {
    if let Ok(raw) = fs::read_to_string(path) {
        if let Ok(s) = serde_json::from_str::<Settings>(&raw) {
            return s;
        }
    }
    Settings::default()
}
fn store_settings(path: &PathBuf, settings: &Settings) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    }
    fs::write(path, serde_json::to_string_pretty(settings).map_err(|e| e.to_string())?)
        .map_err(|e| e.to_string())
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct SystemInfo {
    pub cores: u32,
}

/// First-run defaults tuned to this machine: whisper.cpp scales with
/// threads, so use every logical core (capped) instead of a fixed 4.
fn system_defaults() -> Settings {
    let mut s = Settings::default();
    s.threads = std::thread::available_parallelism()
        .map(|n| n.get() as u32)
        .unwrap_or(4)
        .min(32);
    s
}

#[tauri::command]
pub fn system_info() -> SystemInfo {
    SystemInfo {
        cores: std::thread::available_parallelism().map(|n| n.get() as u32).unwrap_or(4),
    }
}

#[tauri::command]
pub fn default_models_dir(app: AppHandle) -> Result<String, String> {
    Ok(models_dir(&app, &Settings::default())?.to_string_lossy().into_owned())
}

#[tauri::command]
pub fn open_models_dir(app: AppHandle) -> Result<(), String> {
    let dir = stored_models_dir(&app)?;
    fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    #[cfg(windows)]
    std::process::Command::new("explorer").arg(&dir).spawn().map_err(|e| e.to_string())?;
    #[cfg(not(windows))]
    std::process::Command::new(if cfg!(target_os = "macos") { "open" } else { "xdg-open" }).arg(&dir).spawn().map_err(|e| e.to_string())?;
    Ok(())
}

#[tauri::command]
pub fn get_settings(app: AppHandle) -> Result<Settings, String> {
    let path = settings_path(&app)?;
    if !path.exists() {
        return Ok(system_defaults());
    }
    Ok(load_settings(&path))
}

#[tauri::command]
pub fn save_settings(app: AppHandle, settings: Settings) -> Result<(), String> {
    store_settings(&settings_path(&app)?, &settings)
}

/// Spawn a sidecar, record its pid so Cancel can kill it, and wait.
/// Output variant: captures stdout+stderr like `.output()`.
fn tracked_output(command: &mut Command) -> Result<std::process::Output, String> {
    let child = command.stdout(Stdio::piped()).stderr(Stdio::piped())
        .spawn().map_err(|e| e.to_string())?;
    *CURRENT_PID.lock().unwrap() = Some(child.id());
    let out = child.wait_with_output().map_err(|e| e.to_string());
    *CURRENT_PID.lock().unwrap() = None;
    out
}

/// Status variant: no captured output like `.status()`.
fn tracked_status(command: &mut Command) -> Result<std::process::ExitStatus, String> {
    let mut child = command.spawn().map_err(|e| e.to_string())?;
    *CURRENT_PID.lock().unwrap() = Some(child.id());
    let status = child.wait().map_err(|e| e.to_string());
    *CURRENT_PID.lock().unwrap() = None;
    status
}

fn cancelled_err<T>() -> Result<T, String> {
    Err("cancelled".into())
}

/// Engine/model pair must match (e.g. parakeet engine needs a parakeet model).
fn validate_engine_model(engine: &str, model_id: &str) -> Result<(), String> {
    let ok = match engine {
        "whisper" => catalog().iter().any(|m| m.engine == "whisper" && m.id == model_id),
        "parakeet" => model_id == "parakeet-tdt-0.6b-v2",
        "canary" => model_id == "canary-1b-v2",
        _ => return Err(format!("unknown engine '{engine}'")),
    };
    if ok {
        Ok(())
    } else {
        Err(format!("model '{model_id}' does not belong to engine '{engine}' — pick a model in Settings"))
    }
}

/// English-only model ids: "base.en" and quantized variants like
/// "base.en-q8_0" (which do NOT end with ".en").
fn is_en_only_model(model_id: &str) -> bool {
    model_id.ends_with(".en") || model_id.contains(".en-")
}

/// Output extensions enabled in settings, in txt/vtt/srt/json order.
fn enabled_output_exts(settings: &Settings) -> Vec<&'static str> {
    [
        settings.output_txt.then_some("txt"),
        settings.output_vtt.then_some("vtt"),
        settings.output_srt.then_some("srt"),
        settings.output_json.then_some("json"),
    ]
    .into_iter()
    .flatten()
    .collect()
}

/// Parsed WAV header: enough to decide whether a wav already matches
/// what the engines want (mono 16 kHz PCM16) and to get its duration
/// without trusting a fixed 44-byte header (extra chunks break that).
struct WavHeader {
    audio_format: u16, // 1 = PCM
    channels: u16,
    sample_rate: u32,
    byte_rate: u32,
    bits_per_sample: u16,
    data_len: u64,
}

fn parse_wav_header(path: &PathBuf) -> Option<WavHeader> {
    let mut f = fs::File::open(path).ok()?;
    let mut riff = [0u8; 12];
    f.read_exact(&mut riff).ok()?;
    if &riff[0..4] != b"RIFF" || &riff[8..12] != b"WAVE" {
        return None;
    }
    let mut fmt: Option<(u16, u16, u32, u32, u16)> = None;
    loop {
        let mut ch = [0u8; 8];
        if f.read_exact(&mut ch).is_err() {
            return None;
        }
        let size = u32::from_le_bytes(ch[4..8].try_into().ok()?) as u64;
        if &ch[0..4] == b"fmt " {
            let mut buf = vec![0u8; size.min(64) as usize];
            f.read_exact(&mut buf).ok()?;
            if buf.len() < 16 {
                return None;
            }
            fmt = Some((
                u16::from_le_bytes(buf[0..2].try_into().ok()?), // audio_format
                u16::from_le_bytes(buf[2..4].try_into().ok()?), // channels
                u32::from_le_bytes(buf[4..8].try_into().ok()?), // sample_rate
                u32::from_le_bytes(buf[8..12].try_into().ok()?), // byte_rate
                u16::from_le_bytes(buf[14..16].try_into().ok()?), // bits
            ));
            // Payload already consumed; only a pad byte may follow.
            if size % 2 == 1 {
                f.seek(SeekFrom::Current(1)).ok()?;
            }
        } else if &ch[0..4] == b"data" {
            let (audio_format, channels, sample_rate, byte_rate, bits) = fmt?;
            return Some(WavHeader { audio_format, channels, sample_rate, byte_rate, bits_per_sample: bits, data_len: size });
        } else {
            // Skip chunk payload (+ pad byte for odd sizes).
            f.seek(SeekFrom::Current((size + (size % 2)) as i64)).ok()?;
        }
    }
}

/// True if the wav is already mono 16 kHz PCM16 — engines can read it
/// directly, no ffmpeg decode needed.
fn is_conforming_wav(path: &PathBuf) -> bool {
    parse_wav_header(path).map(|h| h.audio_format == 1 && h.channels == 1 && h.sample_rate == 16000 && h.bits_per_sample == 16).unwrap_or(false)
}

/// Duration from the data chunk (byte_rate), falling back to the old
/// len-44 estimate for headers we can't parse.
fn wav_duration_secs(path: &PathBuf) -> Option<f64> {
    if let Some(h) = parse_wav_header(path) {
        if h.byte_rate > 0 {
            return Some(h.data_len as f64 / h.byte_rate as f64);
        }
    }
    let len = fs::metadata(path).ok()?.len();
    if len <= 44 {
        return None;
    }
    Some((len - 44) as f64 / (16000.0 * 2.0))
}

/// Formats whisper-cli decodes internally (verified: mp3/flac/ogg
/// produce identical output to a pre-converted wav, m4a fails).
fn is_whisper_native_audio(path: &PathBuf) -> bool {
    matches!(path.extension().and_then(|e| e.to_str()).map(|e| e.to_ascii_lowercase()).as_deref(),
        Some("wav") | Some("mp3") | Some("flac") | Some("ogg"))
}

/// Whether prepare_one must run ffmpeg for this file/engine.
fn needs_extraction(engine: &str, file: &str) -> bool {
    let p = PathBuf::from(file);
    if engine == "whisper" {
        !is_whisper_native_audio(&p)
    } else {
        !is_conforming_wav(&p)
    }
}

/// Progress fallback duration for a direct (non-ffmpeg) input.
fn input_duration_secs(app: &AppHandle, path: &PathBuf) -> Option<f64> {
    if path.extension().and_then(|e| e.to_str()).map(|e| e.eq_ignore_ascii_case("wav")).unwrap_or(false) {
        return wav_duration_secs(path);
    }
    let ffprobe = find_binary(app, &["ffprobe", "ffprobe.exe"])?;
    let out = cmd(ffprobe)
        .args(["-v", "error", "-show_entries", "format=duration", "-of", "default=noprint_wrappers=1"])
        .arg(path)
        .output()
        .ok()?;
    if !out.status.success() {
        return None;
    }
    String::from_utf8_lossy(&out.stdout).trim().parse().ok()
}

#[tauri::command]
pub fn list_models() -> Vec<ModelInfo> {
    catalog()
}

#[tauri::command]
pub fn model_status(app: AppHandle, id: String) -> Result<bool, String> {
    let p = stored_models_dir(&app)?.join(format!("ggml-{id}.bin"));
    Ok(p.exists())
}

#[tauri::command]
pub fn delete_model(app: AppHandle, id: String) -> Result<(), String> {
    let model = catalog().into_iter().find(|m| m.id == id).ok_or("unknown model")?;
    if model.engine != "whisper" {
        return Err("NVIDIA models live in the Hugging Face cache, not the models folder".into());
    }
    let p = stored_models_dir(&app)?.join(format!("ggml-{id}.bin"));
    if !p.exists() {
        return Err("model is not downloaded".into());
    }
    fs::remove_file(&p).map_err(|e| e.to_string())
}

#[tauri::command]
pub async fn download_model(app: AppHandle, id: String) -> Result<String, String> {
    // curl download blocks for minutes; keep it off the main thread.
    tauri::async_runtime::spawn_blocking(move || download_model_inner(app, id))
        .await
        .map_err(|e| e.to_string())?
}

fn download_model_inner(app: AppHandle, id: String) -> Result<String, String> {
    let model = catalog().into_iter().find(|m| m.id == id).ok_or("unknown model")?;
    if model.engine != "whisper" {
        return Err(format!("{} downloads automatically on first use via NeMo", model.name));
    }
    let url = model.url.ok_or("no download URL")?;
    let dir = stored_models_dir(&app)?;
    fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let dest = dir.join(format!("ggml-{id}.bin"));
    // curl ships with macOS/Linux/Windows 10+; stream to disk, no shell quoting.
    let status = tracked_status(cmd("curl")
        .args(["-fL", "--retry", "3", "-o"])
        .arg(&dest)
        .arg(&url))?;
    if CANCELLED.load(Ordering::SeqCst) {
        let _ = fs::remove_file(&dest);
        return cancelled_err();
    }
    if !status.success() {
        let _ = fs::remove_file(&dest);
        return Err("model download failed".into());
    }
    if let Some(expected) = &model.sha256 {
        let actual = sha256_of(&dest)?;
        if actual != *expected {
            let _ = fs::remove_file(&dest);
            return Err("model checksum mismatch".into());
        }
    }
    Ok(dest.to_string_lossy().into_owned())
}

fn sha256_of(path: &PathBuf) -> Result<String, String> {
    use sha2::{Digest, Sha256};
    // Stream: reading a 3 GB model whole into memory is wasteful.
    let mut f = fs::File::open(path).map_err(|e| e.to_string())?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 1 << 20];
    loop {
        let n = f.read(&mut buf).map_err(|e| e.to_string())?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(hex(&hasher.finalize()))
}
fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

#[tauri::command]
pub fn list_history(app: AppHandle) -> Result<Vec<HistoryEntry>, String> {
    let path = history_path(&app)?;
    if let Ok(raw) = fs::read_to_string(&path) {
        if let Ok(h) = serde_json::from_str::<Vec<HistoryEntry>>(&raw) {
            return Ok(h);
        }
    }
    Ok(Vec::new())
}

#[tauri::command]
pub fn clear_history(app: AppHandle) -> Result<(), String> {
    fs::write(history_path(&app)?, "[]").map_err(|e| e.to_string())
}

fn push_history(app: &AppHandle, entry: HistoryEntry) {
    let mut h = list_history(app.clone()).unwrap_or_default();
    h.insert(0, entry);
    h.truncate(50);
    if let Ok(p) = history_path(app) {
        let _ = fs::write(p, serde_json::to_string_pretty(&h).unwrap_or_default());
    }
}

/// Kill the currently tracked sidecar. TERM first so ffmpeg/whisper-cli
/// can flush, then a hard kill: NeMo's python can defer or swallow
/// SIGTERM inside torch/PyTorch-Lightning compute, which made Cancel
/// look like it did nothing. On Windows /T takes the process tree —
/// taskkill without it leaves python's worker children running.
fn kill_pid(pid: u32) {
    #[cfg(windows)]
    let _ = cmd("taskkill").args(["/PID", &pid.to_string(), "/T", "/F"]).output();
    #[cfg(not(windows))]
    {
        // Negative pid signals the whole process group (see cmd()).
        let group = format!("-{pid}");
        let _ = cmd("kill").args(["-TERM", &group]).output();
        std::thread::sleep(std::time::Duration::from_millis(200));
        let _ = cmd("kill").args(["-9", &group]).output();
    }
}

#[tauri::command]
pub fn cancel_transcription(app: AppHandle) {
    CANCELLED.store(true, Ordering::SeqCst);
    let _ = app.emit("transcribe-stage", serde_json::json!({ "message": "Cancelling…" }));
    if let Ok(pid) = CURRENT_PID.lock() {
        if let Some(pid) = *pid {
            kill_pid(pid);
        }
    }
}

fn find_binary(app: &AppHandle, candidates: &[&str]) -> Option<PathBuf> {
    let mut dirs: Vec<PathBuf> = Vec::new();
    if let Ok(res) = app.path().resource_dir() {
        dirs.push(res.clone());
        dirs.push(res.join("binaries"));
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(d) = exe.parent() {
            dirs.push(d.to_path_buf());
            dirs.push(d.join("binaries"));
        }
    }
    for d in &dirs {
        for name in candidates {
            let p = d.join(name);
            if p.exists() {
                return Some(p);
            }
        }
    }
    // Fall back to PATH.
    Some(PathBuf::from(candidates[0]))
}

fn find_nemo_script(app: &AppHandle) -> Option<PathBuf> {
    let mut dirs: Vec<PathBuf> = Vec::new();
    if let Ok(res) = app.path().resource_dir() {
        dirs.push(res.join("engines"));
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(d) = exe.parent() {
            dirs.push(d.join("engines"));
        }
    }
    dirs.push(PathBuf::from("src-tauri/engines")); // repo checkout (dev)
    dirs.into_iter().map(|d| d.join("nemo_asr.py")).find(|p| p.exists())
}

fn venv_python(dir: &PathBuf) -> Option<PathBuf> {
    let venv = dir.join(".nemo-venv");
    #[cfg(windows)]
    let p = venv.join("Scripts/python.exe");
    #[cfg(not(windows))]
    let p = venv.join("bin/python");
    if p.exists() {
        return Some(p);
    }
    None
}

fn nemo_venv_dir(app: &AppHandle) -> Result<PathBuf, String> {
    Ok(data_dir(app)?.join("nemo-venv"))
}
fn nemo_venv_python(app: &AppHandle) -> Option<PathBuf> {
    let venv = nemo_venv_dir(app).ok()?;
    #[cfg(windows)]
    let p = venv.join("Scripts/python.exe");
    #[cfg(not(windows))]
    let p = venv.join("bin/python");
    p.exists().then_some(p)
}

fn nemo_python(app: Option<&AppHandle>) -> PathBuf {
    if let Ok(p) = std::env::var("VID2TXT_PYTHON") {
        return PathBuf::from(p);
    }
    // Self-installed runtime (ensure_nemo_runtime) lives in app data and
    // works on any machine with no manual setup.
    if let Some(app) = app {
        if let Some(p) = nemo_venv_python(app) {
            return p;
        }
    }
    // Dev setup script creates .nemo-venv at the repo root. The app is
    // often launched from a shortcut/installer, so the working directory
    // is not the repo — also walk up from the exe (e.g.
    // src-tauri/target/release/vid2txt.exe -> repo root).
    if let Ok(d) = std::env::current_dir() {
        if let Some(p) = venv_python(&d) {
            return p;
        }
    }
    if let Ok(exe) = std::env::current_exe() {
        let mut dir = exe.parent().map(|d| d.to_path_buf());
        while let Some(d) = dir {
            if let Some(p) = venv_python(&d) {
                return p;
            }
            dir = d.parent().map(|p| p.to_path_buf());
        }
    }
    #[cfg(windows)]
    return PathBuf::from("python");
    #[cfg(not(windows))]
    return PathBuf::from("python3");
}

#[derive(Serialize, Debug)]
pub struct NemoStatus {
    pub python: bool,
    pub nemo: bool,
    pub torch_cuda: bool,
}

#[tauri::command]
pub async fn nemo_runtime_status(app: AppHandle) -> NemoStatus {
    // Spawns python probes; keep them off the main thread.
    tauri::async_runtime::spawn_blocking(move || nemo_runtime_status_inner(Some(&app)))
        .await
        .unwrap_or(NemoStatus { python: false, nemo: false, torch_cuda: false })
}

fn nemo_runtime_status_inner(app: Option<&AppHandle>) -> NemoStatus {
    // One probe process instead of three: importing torch/nemo costs
    // seconds each, and nemo already loads torch internally.
    let py = nemo_python(app);
    let code = r#"
import sys
try:
    import torch
    cuda = torch.cuda.is_available()
except Exception:
    cuda = False
try:
    import nemo  # noqa: F401
    nemo_ok = True
except Exception:
    nemo_ok = False
print(f"{int(cuda)} {int(nemo_ok)}")
"#;
    let out = tracked_output(cmd(&py).arg("-c").arg(code));
    match out {
        Ok(out) if out.status.success() => {
            let stdout_text = String::from_utf8_lossy(&out.stdout).into_owned();
            let parts: Vec<&str> = stdout_text.split_whitespace().collect();
            if parts.len() == 2 {
                return NemoStatus { python: true, torch_cuda: parts[0] == "1", nemo: parts[1] == "1" };
            }
            NemoStatus { python: true, nemo: false, torch_cuda: false }
        }
        _ => NemoStatus { python: false, nemo: false, torch_cuda: false },
    }
}

// --- Self-installing NeMo runtime -----------------------------------------
// Downloads uv, then Python 3.12 + torch + nemo_toolkit into app data.
// CUDA torch is used only when an NVIDIA GPU is detected; otherwise CPU
// torch. This replaces scripts/setup-nemo for end users.
const UV_VERSION: &str = "0.14.0";

#[cfg(any(
    all(windows, target_arch = "x86_64"),
    all(windows, target_arch = "aarch64"),
    all(target_os = "macos", target_arch = "x86_64"),
    all(target_os = "macos", target_arch = "aarch64"),
    all(target_os = "linux", target_arch = "x86_64"),
    all(target_os = "linux", target_arch = "aarch64"),
))]
fn uv_asset() -> Option<(&'static str, String)> {
    #[cfg(all(windows, target_arch = "x86_64"))]
    let file = "uv-x86_64-pc-windows-msvc.zip";
    #[cfg(all(windows, target_arch = "aarch64"))]
    let file = "uv-aarch64-pc-windows-msvc.zip";
    #[cfg(all(target_os = "macos", target_arch = "x86_64"))]
    let file = "uv-x86_64-apple-darwin.tar.gz";
    #[cfg(all(target_os = "macos", target_arch = "aarch64"))]
    let file = "uv-aarch64-apple-darwin.tar.gz";
    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    let file = "uv-x86_64-unknown-linux-gnu.tar.gz";
    #[cfg(all(target_os = "linux", target_arch = "aarch64"))]
    let file = "uv-aarch64-unknown-linux-gnu.tar.gz";
    Some((file, format!("https://github.com/astral-sh/uv/releases/download/{UV_VERSION}/{file}")))
}

#[cfg(not(any(
    all(windows, target_arch = "x86_64"),
    all(windows, target_arch = "aarch64"),
    all(target_os = "macos", target_arch = "x86_64"),
    all(target_os = "macos", target_arch = "aarch64"),
    all(target_os = "linux", target_arch = "x86_64"),
    all(target_os = "linux", target_arch = "aarch64"),
)))]
fn uv_asset() -> Option<(&'static str, String)> {
    None
}

fn run_cmd(app: &AppHandle, step: &str, prog: &str, args: &[&str]) -> Result<(), String> {
    let _ = app.emit("nemo-setup-progress", serde_json::json!({ "step": step, "message": step }));
    let out = tracked_output(cmd(prog).args(args))?;
    if CANCELLED.load(Ordering::SeqCst) {
        return cancelled_err();
    }
    if !out.status.success() {
        let err = String::from_utf8_lossy(&out.stderr);
        let tail: Vec<&str> = err.lines().rev().take(3).collect();
        return Err(format!("NeMo setup failed at '{step}': {}", tail.join(" | ")));
    }
    Ok(())
}

fn has_nvidia_gpu() -> bool {
    cmd("nvidia-smi").arg("--query-gpu=name").arg("--format=csv,noheader")
        .stdout(Stdio::null()).stderr(Stdio::null())
        .status().map(|s| s.success()).unwrap_or(false)
}

fn recover_nested_uv(tools: &PathBuf, uv_bin: &PathBuf) -> Result<bool, String> {
    if uv_bin.exists() {
        return Ok(true);
    }
    let Some(name) = uv_bin.file_name() else {
        return Ok(false);
    };
    for entry in fs::read_dir(tools).map_err(|e| e.to_string())? {
        let entry = entry.map_err(|e| e.to_string())?;
        let dir = entry.path();
        let candidate = dir.join(name);
        if dir.is_dir() && candidate.is_file() {
            fs::rename(&candidate, uv_bin).map_err(|e| e.to_string())?;
            return Ok(true);
        }
    }
    Ok(false)
}

#[tauri::command]
pub async fn ensure_nemo_runtime(app: AppHandle) -> Result<(), String> {
    tauri::async_runtime::spawn_blocking(move || ensure_nemo_runtime_inner(&app))
        .await
        .map_err(|e| e.to_string())?
}

fn ensure_nemo_runtime_inner(app: &AppHandle) -> Result<(), String> {
    if CANCELLED.load(Ordering::SeqCst) {
        return cancelled_err();
    }
    if nemo_runtime_status_inner(Some(app)).nemo {
        return Ok(());
    }
    let (asset, url) = uv_asset().ok_or("unsupported platform for automatic NeMo setup")?;
    let tools = data_dir(app)?.join("nemo-tools");
    fs::create_dir_all(&tools).map_err(|e| e.to_string())?;
    #[cfg(windows)]
    let uv_bin = tools.join("uv.exe");
    #[cfg(not(windows))]
    let uv_bin = tools.join("uv");
    if !uv_bin.exists() {
        recover_nested_uv(&tools, &uv_bin)?;
    }
    if !uv_bin.exists() {
        let _ = app.emit("nemo-setup-progress", serde_json::json!({ "step": "download-uv", "message": "Downloading NeMo setup tools" }));
        let archive = tools.join(asset);
        let status = tracked_status(cmd("curl")
            .args(["-fL", "--retry", "3", "-o"]).arg(&archive).arg(&url))?;
        if CANCELLED.load(Ordering::SeqCst) {
            return cancelled_err();
        }
        if !status.success() {
            return Err("failed to download uv (needed for NeMo setup)".into());
        }
        // The Windows asset is a zip (tar can't read it); darwin/linux
        // assets are tar.gz. PowerShell Expand-Archive is built into
        // Windows 10+; tar handles the unix archives.
        #[cfg(windows)]
        let status = tracked_status(cmd("powershell.exe")
            .args(["-NoProfile", "-Command", &format!("Expand-Archive -Path '{}' -DestinationPath '{}' -Force", archive.to_string_lossy(), tools.to_string_lossy())]))?;
        #[cfg(not(windows))]
        let status = tracked_status(cmd("tar").args(["-xf"]).arg(&archive).arg("-C").arg(&tools))?;
        if !status.success() {
            return Err("failed to unpack uv".into());
        }
        recover_nested_uv(&tools, &uv_bin)?;
        if !uv_bin.exists() {
            return Err("failed to locate uv after unpacking".into());
        }
        let _ = fs::remove_file(&archive);
    }
    let uv = uv_bin.to_string_lossy().into_owned();
    let venv = nemo_venv_dir(app)?;
    let venv_py = {
        #[cfg(windows)]
        { venv.join("Scripts/python.exe") }
        #[cfg(not(windows))]
        { venv.join("bin/python") }
    };
    if !venv_py.exists() {
        run_cmd(app, "Installing Python 3.12", &uv, &["python", "install", "3.12"])?;
        run_cmd(app, "Creating Python environment", &uv, &["venv", "--python", "3.12", &venv.to_string_lossy()])?;
    }
    let py = venv_py.to_string_lossy().into_owned();
    let cuda = has_nvidia_gpu();
    let torch_args: Vec<&str> = if cuda {
        vec!["pip", "install", "--python", &py, "torch<2.16", "--index-url", "https://download.pytorch.org/whl/cu128"]
    } else {
        vec!["pip", "install", "--python", &py, "torch<2.16"]
    };
    run_cmd(app, if cuda { "Installing CUDA PyTorch (large download)" } else { "Installing PyTorch" }, &uv, &torch_args)?;
    run_cmd(app, "Installing NeMo", &uv, &["pip", "install", "--python", &py, "nemo_toolkit[asr]", "pyyaml"])?;
    if cuda {
        // nemo_toolkit pulls a CPU torch from PyPI — put CUDA back on top.
        run_cmd(app, "Restoring CUDA PyTorch", &uv, &["pip", "install", "--python", &py, "--reinstall", "torch<2.16", "--index-url", "https://download.pytorch.org/whl/cu128"])?;
    }
    if !nemo_runtime_status_inner(Some(app)).nemo {
        return Err("NeMo setup finished but the runtime still cannot be imported".into());
    }
    let _ = app.emit("nemo-setup-progress", serde_json::json!({ "step": "done", "message": "NeMo runtime ready" }));
    Ok(())
}

pub struct NemoJobResult {
    pub out_base: PathBuf,
    pub result: Result<Vec<String>, String>,
    pub duration_secs: f64,
}

/// Persistent NeMo sidecar: one Python process stays loaded between
/// runs when model/device/threads match, so a second transcript does
/// not pay the model load again. Jobs go over stdin as JSON lines;
/// @@JOB@@/@@DONE@@/@@FAIL@@ markers drive progress and results.
/// Cancel kills the daemon (same as before) and the next run reloads.
fn run_nemo_batch(app: &AppHandle, settings: &Settings, jobs: &[(PathBuf, PathBuf)]) -> Vec<NemoJobResult> {
    let script = match find_nemo_script(app) {
        Some(s) => s,
        None => return jobs.iter().map(|(_, out)| NemoJobResult { out_base: out.clone(), result: Err("src-tauri/engines/nemo_asr.py not found (bundle it with the app)".into()), duration_secs: 0.0 }).collect(),
    };
    let formats = [
        settings.output_txt.then_some("txt"),
        settings.output_vtt.then_some("vtt"),
        settings.output_srt.then_some("srt"),
        settings.output_json.then_some("json"),
    ]
    .into_iter().flatten().collect::<Vec<_>>().join(",");
    if formats.is_empty() {
        return jobs.iter().map(|(_, out)| NemoJobResult { out_base: out.clone(), result: Err("enable at least one output format".into()), duration_secs: 0.0 }).collect();
    }
    if CANCELLED.load(Ordering::SeqCst) {
        return jobs.iter().map(|(_, out)| NemoJobResult { out_base: out.clone(), result: Err("cancelled".into()), duration_secs: 0.0 }).collect();
    }
    let device = if settings.gpu { "auto" } else { "cpu" };
    // Hold the daemon lock for the whole batch: one caller at a time.
    let mut guard = NEMO_DAEMON.lock().unwrap();
    let reusable = match guard.as_mut() {
        Some(d) => d.model_id == settings.model_id && d.device == device && d.threads == settings.threads
            && d.child.try_wait().map(|s| s.is_none()).unwrap_or(false),
        None => false,
    };
    if !reusable {
        if let Some(mut old) = guard.take() {
            let _ = old.child.kill();
        }
        match spawn_nemo_daemon(app, settings, &script, device) {
            Ok(d) => *guard = Some(d),
            Err(e) => return jobs.iter().map(|(_, out)| NemoJobResult { out_base: out.clone(), result: Err(e.clone()), duration_secs: 0.0 }).collect(),
        }
    }
    let daemon = guard.as_mut().unwrap();
    *CURRENT_PID.lock().unwrap() = Some(daemon.child.id());
    let mut write_failed = false;
    for (wav, out) in jobs {
        let line = serde_json::json!({
            "wav": wav.to_string_lossy(),
            "out": out.to_string_lossy(),
            "formats": formats,
            "word_timestamps": settings.word_timestamps,
        });
        if writeln!(daemon.stdin, "{line}").is_err() {
            write_failed = true;
            break;
        }
    }
    let _ = daemon.stdin.flush();
    // out_base -> (outputs, duration) for jobs the sidecar finished.
    let mut done: std::collections::HashMap<String, (Vec<String>, f64)> = std::collections::HashMap::new();
    let mut finished = 0usize;
    let mut current_duration = 1.0f64;
    let mut best_pct: u8 = 0;
    let mut cancelled = false;
    if !write_failed {
        for line in BufReader::new(&mut daemon.stdout).lines().flatten() {
            if CANCELLED.load(Ordering::SeqCst) {
                cancelled = true;
                break;
            }
            if let Some(message) = nemo_stage_message(&line) {
                let _ = app.emit("transcribe-stage", serde_json::json!({ "message": message }));
                continue;
            }
            if let Some(rest) = line.strip_prefix("@@JOB@@ ") {
                current_duration = wav_duration_secs(&PathBuf::from(rest)).unwrap_or(1.0);
                best_pct = 0;
                continue;
            }
            if let Some(rest) = line.strip_prefix("@@DONE@@ ") {
                if let Some((out, secs)) = rest.rsplit_once(' ') {
                    if let Ok(d) = secs.parse::<f64>() {
                        done.insert(out.to_string(), (formats.split(',').map(|e| format!("{}.{}", out, e)).collect(), d));
                    }
                }
                finished += 1;
                if finished >= jobs.len() { break; }
                continue;
            }
            if line.starts_with("@@FAIL@@ ") {
                finished += 1;
                if finished >= jobs.len() { break; }
                continue;
            }
            if let Some(end) = line.find(" --> ") {
                if let Some(ts) = line[end + 5..].split(']').next().and_then(parse_timestamp) {
                    let pct = ((ts / current_duration * 100.0).min(100.0) as u8).max(best_pct);
                    if pct != best_pct {
                        best_pct = pct;
                        let _ = app.emit("transcribe-progress", serde_json::json!({ "progress": pct }));
                    }
                }
            }
        }
    }
    // Cancel kills the daemon, so stdout just ends: re-check here or
    // it looks like a crash. A dead daemon is dropped so the next run
    // spawns a fresh one; a healthy one stays for the next batch.
    cancelled |= CANCELLED.load(Ordering::SeqCst);
    let stderr_err = if cancelled || write_failed || finished < jobs.len() {
        let daemon = guard.as_mut().unwrap();
        let tail = daemon.stderr_tail.lock().unwrap().join("\n");
        let _ = daemon.child.kill();
        *guard = None;
        if cancelled { String::new() } else {
            format!("nemo sidecar failed - check the NeMo runtime setup\n{tail}")
        }
    } else {
        String::new()
    };
    *CURRENT_PID.lock().unwrap() = None;
    jobs.iter().map(|(_, out)| {
        let key = out.to_string_lossy().into_owned();
        if let Some((outputs, duration_secs)) = done.remove(&key) {
            let _ = app.emit("transcribe-progress", serde_json::json!({ "progress": 100 }));
            NemoJobResult { out_base: out.clone(), result: Ok(outputs), duration_secs }
        } else if cancelled {
            NemoJobResult { out_base: out.clone(), result: Err("cancelled".into()), duration_secs: 0.0 }
        } else {
            NemoJobResult { out_base: out.clone(), result: Err(if stderr_err.is_empty() { "nemo sidecar exited without completing this job".into() } else { stderr_err.clone() }), duration_secs: 0.0 }
        }
    }).collect()
}

/// Status-bar text for nemo_asr.py's `@@STAGE@@ msg` and
/// `@@DOWNLOAD@@ bytes total` lines; None for any other line.
fn nemo_stage_message(line: &str) -> Option<String> {
    if let Some(msg) = line.strip_prefix("@@STAGE@@ ") {
        return Some(msg.trim().to_string());
    }
    let (got, total) = line.strip_prefix("@@DOWNLOAD@@ ")?.split_once(' ')?;
    let gb = |s: &str| s.trim().parse::<f64>().ok().map(|b| b / 1e9);
    Some(format!("Downloading model {:.1} / {:.1} GB", gb(got)?, gb(total)?))
}

fn parse_timestamp(s: &str) -> Option<f64> {
    // "00:01:23.456" -> seconds
    let parts: Vec<&str> = s.split(':').collect();
    if parts.len() != 3 {
        return None;
    }
    let (h, m, sec) = (parts[0].parse::<f64>().ok()?, parts[1].parse::<f64>().ok()?, parts[2].parse::<f64>().ok()?);
    Some(h * 3600.0 + m * 60.0 + sec)
}

fn parse_total_seconds(stderr_line: &str) -> Option<f64> {
    // whisper.cpp: "processing 'x.wav' (12345 samples, 12.3 sec), ..."
    let idx = stderr_line.find("samples, ")?;
    let rest = &stderr_line[idx + "samples, ".len()..];
    let num: String = rest.chars().take_while(|c| c.is_ascii_digit() || *c == '.').collect();
    num.parse().ok()
}

fn run_ffmpeg(app: &AppHandle, input: &str, wav: &PathBuf) -> Result<(), String> {
    let ffmpeg = find_binary(app, &["ffmpeg", "ffmpeg.exe"]).ok_or("ffmpeg not found")?;
    let mut child = cmd(ffmpeg)
        .args(["-y", "-hide_banner", "-loglevel", "error", "-i", input, "-map", "0:a:0", "-vn", "-sn", "-dn", "-acodec", "pcm_s16le", "-ac", "1", "-ar", "16000"])
        .arg(wav)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|e| e.to_string())?;
    *CURRENT_PID.lock().unwrap() = Some(child.id());
    let status = child.wait().map_err(|e| e.to_string())?;
    *CURRENT_PID.lock().unwrap() = None;
    if CANCELLED.load(Ordering::SeqCst) {
        return Err("cancelled".into());
    }
    if status.success() {
        Ok(())
    } else {
        Err(format!("ffmpeg exited with {status}"))
    }
}

/// Build the whisper-cli argument list from settings. Pure, so every
/// setting's effect on the invocation can be unit-tested.
fn whisper_args(settings: &Settings, model_path: &PathBuf, wav: &PathBuf, out_base: &PathBuf) -> Result<Vec<String>, String> {
    if !(settings.output_txt || settings.output_vtt || settings.output_srt || settings.output_json) {
        return Err("enable at least one output format".into());
    }
    let mut args: Vec<String> = vec![
        "-m".into(), model_path.to_string_lossy().into_owned(),
        "-f".into(), wav.to_string_lossy().into_owned(),
        "-l".into(), settings.language.clone(),
        "-t".into(), settings.threads.to_string(),
        "-p".into(), settings.processors.to_string(),
        "-of".into(), out_base.to_string_lossy().into_owned(),
    ];
    if settings.output_txt { args.push("-otxt".into()); }
    if settings.output_vtt { args.push("-ovtt".into()); }
    if settings.output_srt { args.push("-osrt".into()); }
    // -owts writes an empty karaoke script on non-macOS (it needs a font
    // path), so word timings go into the JSON instead (-ojf includes words).
    if settings.output_json && settings.word_timestamps { args.push("-ojf".into()); }
    else if settings.output_json { args.push("-oj".into()); }
    if settings.translate { args.push("-tr".into()); }
    // Flash attention is a free speed-up where the backend supports it;
    // a crash still falls through to the GPU-off retry in run_whisper.
    if settings.gpu { args.push("-fa".into()); } else { args.push("-ng".into()); }
    if !settings.initial_prompt.is_empty() {
        args.push("--prompt".into());
        args.push(settings.initial_prompt.clone());
    }
    Ok(args)
}

fn run_whisper(app: &AppHandle, settings: &Settings, model_path: &PathBuf, wav: &PathBuf, out_base: &PathBuf, source: &PathBuf) -> Result<Vec<String>, String> {
    match run_whisper_once(app, settings, model_path, wav, out_base, source) {
        Ok(outs) => Ok(outs),
        // GPU (Metal/CUDA/Vulkan) aborting is not fatal: retry once on
        // CPU instead of failing every transcription on a machine where
        // the GPU path crashes (e.g. Metal unavailable on macOS, driver
        // JIT crashes on Vulkan). Any failure retries — a crashed GPU
        // run must never sink a job that CPU can still do.
        Err(_) if settings.gpu => {
            let mut cpu = settings.clone();
            cpu.gpu = false;
            run_whisper_once(app, &cpu, model_path, wav, out_base, source)
        }
        Err(e) => Err(e),
    }
}

fn run_whisper_once(app: &AppHandle, settings: &Settings, model_path: &PathBuf, wav: &PathBuf, out_base: &PathBuf, source: &PathBuf) -> Result<Vec<String>, String> {
    let bin = find_binary(app, &["whisper-cli", "whisper-cli.exe", "main", "main.exe"])
        .ok_or("whisper sidecar not found (build it with scripts/build-whisper.sh)")?;
    let args = whisper_args(settings, model_path, wav, out_base)?;

    let mut child = cmd(bin)
        .args(&args)
        // NV_cooperative_matrix2 shaders crash NVIDIA's driver JIT on
        // Blackwell cards (0xc000001d). whisper.cpp's own CI disables
        // them too; coopmat1 keeps GPU accel working. No-op elsewhere —
        // only the Vulkan backend reads these.
        .env("GGML_VK_DISABLE_COOPMAT2", "1")
        .env("GGML_VK_DISABLE_COOPMAT2_DECODE_VECTOR", "1")
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| e.to_string())?;
    *CURRENT_PID.lock().unwrap() = Some(child.id());

    // stderr thread: total duration for progress, plus a tail of
    // recent lines so a crash reports *why* instead of bare status.
    let mut stderr = child.stderr.take().unwrap();
    let total: std::sync::Arc<Mutex<Option<f64>>> = std::sync::Arc::new(Mutex::new(None));
    let total_clone = total.clone();
    let tail: std::sync::Arc<Mutex<Vec<String>>> = std::sync::Arc::new(Mutex::new(Vec::new()));
    let tail_clone = tail.clone();
    let stderr_handle = std::thread::spawn(move || {
        let reader = BufReader::new(&mut stderr);
        for line in reader.lines().flatten() {
            if let Some(sec) = parse_total_seconds(&line) {
                *total_clone.lock().unwrap() = Some(sec);
            }
            let mut t = tail_clone.lock().unwrap();
            t.push(line);
            if t.len() > 15 { t.remove(0); }
        }
    });

    // Fallback total from the wav itself: the stderr thread may not
    // have reported yet when the first segments arrive, and emitting
    // 0% until then made the counter look stuck.
    // Direct inputs (mp3/flac/ogg) have no wav header, so probe
    // duration once; converted wavs parse their header directly.
    let fallback_total = input_duration_secs(app, wav);
    // Segments arrive out of audio order when processors > 1, and the
    // last segment may end before the clip does (trailing silence).
    // Track the maximum and never let the counter go backwards.
    let mut best_pct: u8 = 0;
    let mut stdout = child.stdout.take().unwrap();
    let reader = BufReader::new(&mut stdout);
    for line in reader.lines().flatten() {
        if CANCELLED.load(Ordering::SeqCst) {
            let _ = child.kill();
            let _ = child.wait();
            let _ = stderr_handle.join();
            *CURRENT_PID.lock().unwrap() = None;
            return Err("cancelled".into());
        }
        // "[00:00:01.000 --> 00:00:03.000]"
        if let (Some(start), Some(end)) = (line.find('['), line.find(" --> ")) {
            if let Some(ts) = line[end + 5..].split(']').next().and_then(parse_timestamp) {
                if let Some(t) = (*total.lock().unwrap()).or(fallback_total) {
                    let pct = ((ts / t * 100.0).min(100.0) as u8).max(best_pct);
                    if pct != best_pct {
                        best_pct = pct;
                        let _ = app.emit("transcribe-progress", serde_json::json!({
                            "path": source.to_string_lossy(),
                            "progress": pct,
                        }));
                    }
                }
                let _ = start;
            }
        }
    }
    let status = child.wait().map_err(|e| e.to_string())?;
    let _ = stderr_handle.join();
    *CURRENT_PID.lock().unwrap() = None;
    // Cancel kills the child, so stdout usually just ends: no further
    // line arrives for the in-loop check to see.
    if CANCELLED.load(Ordering::SeqCst) {
        return Err("cancelled".into());
    }
    if !status.success() {
        let tail = tail.lock().unwrap().clone();
        return Err(format!("whisper exited with {status}{}", if tail.is_empty() { String::new() } else { format!("\n{}", tail.join("\n")) }));
    }
    // Last segment may end before the clip does; report 100% on success.
    let _ = app.emit("transcribe-progress", serde_json::json!({
        "path": source.to_string_lossy(),
        "progress": 100,
    }));
    let exts = enabled_output_exts(settings);
    Ok(exts
        .iter()
        .map(|e| format!("{}.{}", out_base.to_string_lossy(), e))
        .collect())
}

#[tauri::command]
pub async fn transcribe_batch(app: AppHandle, files: Vec<String>, settings: Settings) -> Result<Vec<JobResult>, String> {
    // Blocking work (ffmpeg/whisper subprocesses) must not run on the
    // main thread: a synchronous command here froze the window and
    // starved the cancel command behind it.
    tauri::async_runtime::spawn_blocking(move || transcribe_batch_inner(app, files, settings))
        .await
        .map_err(|e| e.to_string())?
}

fn transcribe_batch_inner(app: AppHandle, files: Vec<String>, settings: Settings) -> Result<Vec<JobResult>, String> {
    // Reset up front: everything below (runtime probe, NeMo setup,
    // model download) can take minutes and must stay cancellable.
    CANCELLED.store(false, Ordering::SeqCst);
    let mut settings = settings;
    if settings.engine == "whisper" {
        // Parallel mode (-p > 1) prints each chunk's segments in one
        // burst when that chunk finishes, so the progress counter
        // hangs at ~50% (chunk 1 done) then flashes to 100%. Single
        // processor reports segments incrementally. Threads still
        // parallelize the encoder, so speed is not lost.
        settings.processors = 1;
    }
    if settings.threads == 0 || settings.processors == 0 {
        return Err("threads and processors must be at least 1".into());
    }
    validate_engine_model(&settings.engine, &settings.model_id)?;
    if settings.engine == "whisper" && is_en_only_model(&settings.model_id) && settings.language != "en" && settings.language != "auto" {
        return Err(format!("model '{}' is English-only — use language 'en' or a multilingual model", settings.model_id));
    }
    if CANCELLED.load(Ordering::SeqCst) {
        return cancelled_err();
    }
    if settings.engine != "whisper" && !nemo_runtime_status_inner(Some(&app)).nemo {
        // Self-install the runtime (Python 3.12 + NeMo) into app data —
        // non-technical users never run a setup script.
        ensure_nemo_runtime_inner(&app)?;
        if CANCELLED.load(Ordering::SeqCst) {
            return cancelled_err();
        }
        if !nemo_runtime_status_inner(Some(&app)).nemo {
            return Err("NeMo runtime setup did not complete — check your internet connection and try again".into());
        }
    }
    let model_path = if settings.engine == "whisper" {
        let p = models_dir(&app, &settings)?.join(format!("ggml-{}.bin", settings.model_id));
        if !p.exists() {
            // First use: fetch the model automatically instead of
            // making a new user hunt for a Download button.
            download_model_inner(app.clone(), settings.model_id.clone())?;
        }
        p
    } else {
        PathBuf::new() // NeMo downloads its model on first use
    };
    if CANCELLED.load(Ordering::SeqCst) {
        return cancelled_err();
    }
    if settings.engine == "whisper" {
        return transcribe_whisper_batch(app, files, settings, model_path);
    }
    transcribe_nemo_batch(app, files, settings)
}

/// A file ready to transcribe: either the source itself (engines decode
/// it directly) or a freshly extracted temp wav. Temp files live only
/// for the batch — nothing is cached across runs, so keep_temp=false
/// still deletes all extracted audio.
struct Prepared {
    /// Original dropped/selected file — shown in progress/history even
    /// when `input` is a temp wav extracted from it.
    source: PathBuf,
    input: PathBuf,
    out_base: PathBuf,
    temp: Option<PathBuf>,
}

fn prepare_one(app: &AppHandle, settings: &Settings, file: &str) -> Result<Prepared, String> {
    if CANCELLED.load(Ordering::SeqCst) {
        return Err("cancelled".into());
    }
    let source = PathBuf::from(file);
    let stem = source.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_else(|| "transcript".into());
    let out_dir = settings.output_dir.as_deref().map(PathBuf::from).unwrap_or_else(|| source.parent().map(|p| p.to_path_buf()).unwrap_or_else(|| PathBuf::from(".")));
    fs::create_dir_all(&out_dir).map_err(|e| e.to_string())?;
    let out_base = out_dir.join(&stem);
    if !settings.overwrite {
        for ext in enabled_output_exts(settings) {
            if out_base.with_extension(ext).exists() {
                return Err(format!("output already exists: {}.{ext} (enable overwrite in Settings)", out_base.to_string_lossy()));
            }
        }
    }
    if !needs_extraction(&settings.engine, file) {
        return Ok(Prepared { source: source.clone(), input: source, out_base, temp: None });
    }
    let temp_dir = std::env::temp_dir().join("vid2txt");
    fs::create_dir_all(&temp_dir).map_err(|e| e.to_string())?;
    let unique = format!("{}-{}-{}", stem, std::process::id(),
        std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0));
    let wav = temp_dir.join(format!("{unique}.wav"));
    run_ffmpeg(app, file, &wav)?;
    Ok(Prepared { source, input: wav.clone(), out_base, temp: Some(wav) })
}

fn cleanup_temp(settings: &Settings, prepared: &Prepared) {
    if !settings.keep_temp {
        if let Some(temp) = &prepared.temp {
            let _ = fs::remove_file(temp);
        }
    }
}

fn run_prepared(app: &AppHandle, settings: &Settings, model_path: &PathBuf, prepared: Prepared) -> Result<Vec<String>, String> {
    let result = run_whisper(app, settings, model_path, &prepared.input, &prepared.out_base, &prepared.source);
    cleanup_temp(settings, &prepared);
    result
}

fn record_outcome(app: &AppHandle, settings: &Settings, file: &str, outcome: Result<Vec<String>, String>, duration_secs: f64) -> JobResult {
    match outcome {
        Ok(outputs) => {
            if settings.history_enabled {
                push_history(app, HistoryEntry {
                    path: file.to_string(), engine: settings.engine.clone(), model_id: settings.model_id.clone(),
                    language: settings.language.clone(), status: "done".into(),
                    finished_at: chrono_now(), outputs: outputs.clone(), duration_secs: Some(duration_secs),
                });
            }
            JobResult { path: file.to_string(), status: "done".into(), error: None, outputs, duration_secs: Some(duration_secs) }
        }
        Err(e) => {
            let status = if e == "cancelled" { "cancelled" } else { "error" };
            if settings.history_enabled {
                push_history(app, HistoryEntry {
                    path: file.to_string(), engine: settings.engine.clone(), model_id: settings.model_id.clone(),
                    language: settings.language.clone(), status: status.into(),
                    finished_at: chrono_now(), outputs: vec![], duration_secs: Some(duration_secs),
                });
            }
            JobResult { path: file.to_string(), status: status.into(), error: Some(e), outputs: vec![], duration_secs: Some(duration_secs) }
        }
    }
}

fn transcribe_whisper_batch(app: AppHandle, files: Vec<String>, settings: Settings, model_path: PathBuf) -> Result<Vec<JobResult>, String> {
    let mut results = Vec::new();
    if files.is_empty() {
        return Ok(results);
    }
    let mut current_file = files[0].clone();
    let mut current_started = std::time::Instant::now();
    let mut current: Result<Prepared, String> = prepare_one(&app, &settings, &current_file);
    for idx in 0..files.len() {
        let _ = app.emit("job-start", serde_json::json!({ "path": current_file }));
        // Prefetch: extract the next file on a worker while this one
        // transcribes. Direct inputs prepare instantly, so only spawn
        // a thread when ffmpeg is actually needed.
        let next_file = files.get(idx + 1).cloned();
        let next_started = std::time::Instant::now();
        let (outcome, next) = std::thread::scope(|s| {
            let prep_handle = next_file.as_ref().filter(|f| needs_extraction(&settings.engine, f)).map(|f| s.spawn(|| prepare_one(&app, &settings, f)));
            let outcome = match current {
                Ok(p) => run_prepared(&app, &settings, &model_path, p),
                Err(e) => Err(e),
            };
            let next: Option<(String, Result<Prepared, String>)> = match prep_handle {
                Some(h) => next_file.clone().map(|f| (f, h.join().unwrap_or_else(|_| Err("prep thread panicked".into())))),
                None => next_file.as_ref().map(|f| (f.clone(), prepare_one(&app, &settings, f))),
            };
            (outcome, next)
        });
        results.push(record_outcome(&app, &settings, &current_file, outcome, current_started.elapsed().as_secs_f64()));
        match next {
            Some((next_file, next_prep)) => {
                current_file = next_file;
                current_started = next_started;
                current = next_prep;
            }
            None => break,
        }
    }
    Ok(results)
}

fn transcribe_nemo_batch(app: AppHandle, files: Vec<String>, settings: Settings) -> Result<Vec<JobResult>, String> {
    // Prepare every file first (ffmpeg only where needed), then run
    // NeMo once for the whole batch — one model load, not one per file.
    let mut prepared: Vec<(String, Result<Prepared, String>)> = Vec::new();
    for file in files {
        let _ = app.emit("job-start", serde_json::json!({ "path": file }));
        prepared.push((file.clone(), prepare_one(&app, &settings, &file)));
    }
    let jobs: Vec<(PathBuf, PathBuf)> = prepared.iter().filter_map(|(_, p)| p.as_ref().ok()).map(|p| (p.input.clone(), p.out_base.clone())).collect();
    let job_results: Vec<NemoJobResult> = if jobs.is_empty() { Vec::new() } else { run_nemo_batch(&app, &settings, &jobs) };
    let mut by_out: std::collections::HashMap<String, NemoJobResult> = job_results.into_iter().map(|r| (r.out_base.to_string_lossy().into_owned(), r)).collect();
    let mut results = Vec::new();
    for (file, prep) in prepared {
        let result = match prep {
            Ok(p) => {
                let r = by_out.remove(&p.out_base.to_string_lossy().into_owned())
                    .unwrap_or_else(|| NemoJobResult { out_base: p.out_base.clone(), result: Err("nemo job missing from results".into()), duration_secs: 0.0 });
                cleanup_temp(&settings, &p);
                record_outcome(&app, &settings, &file, r.result, r.duration_secs.max(0.0))
            }
            Err(e) => record_outcome(&app, &settings, &file, Err(e), 0.0),
        };
        results.push(result);
    }
    Ok(results)
}

fn chrono_now() -> String {
    // Avoid a chrono dependency: seconds since epoch, ISO-ish enough for history display.
    let secs = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
    format!("{secs}")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults_are_whisper_base_en() {
        let s = Settings::default();
        assert_eq!(s.engine, "whisper");
        assert_eq!(s.model_id, "base.en-q8_0");
    }

    fn write_test_wav(path: &PathBuf, channels: u16, sample_rate: u32, bits: u16, data_len: u32) {
        let byte_rate = sample_rate * channels as u32 * bits as u32 / 8;
        let mut bytes = Vec::new();
        bytes.extend_from_slice(b"RIFF");
        bytes.extend_from_slice(&0u32.to_le_bytes());
        bytes.extend_from_slice(b"WAVE");
        bytes.extend_from_slice(b"fmt ");
        bytes.extend_from_slice(&16u32.to_le_bytes());
        bytes.extend_from_slice(&1u16.to_le_bytes()); // PCM
        bytes.extend_from_slice(&channels.to_le_bytes());
        bytes.extend_from_slice(&sample_rate.to_le_bytes());
        bytes.extend_from_slice(&byte_rate.to_le_bytes());
        bytes.extend_from_slice(&(channels * bits / 8).to_le_bytes());
        bytes.extend_from_slice(&bits.to_le_bytes());
        bytes.extend_from_slice(b"data");
        bytes.extend_from_slice(&data_len.to_le_bytes());
        bytes.extend_from_slice(&vec![0u8; data_len as usize]);
        fs::write(path, bytes).unwrap();
    }

    #[test]
    fn conforming_wav_detected_and_duration_parsed() {
        let dir = std::env::temp_dir().join(format!("vid2txt-wav-test-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let ok = dir.join("ok.wav");
        write_test_wav(&ok, 1, 16000, 16, 16000 * 2); // 1.0 sec
        assert!(is_conforming_wav(&ok));
        assert_eq!(wav_duration_secs(&ok), Some(1.0));
        let stereo = dir.join("stereo.wav");
        write_test_wav(&stereo, 2, 44100, 16, 44100 * 4);
        assert!(!is_conforming_wav(&stereo));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn extraction_decision_by_engine_and_format() {
        assert!(!needs_extraction("whisper", "song.mp3"));
        assert!(!needs_extraction("whisper", "song.flac"));
        assert!(!needs_extraction("whisper", "song.ogg"));
        assert!(needs_extraction("whisper", "song.m4a"));
        assert!(needs_extraction("whisper", "clip.mp4"));
        assert!(needs_extraction("parakeet", "song.mp3"));
    }

    #[test]
    fn catalog_has_all_whisper_plus_nvidia() {
        let c = catalog();
        assert!(c.iter().any(|m| m.id == "large-v3-turbo" && m.available));
        assert!(c.iter().any(|m| m.id == "parakeet-tdt-0.6b-v2" && m.engine == "parakeet"));
        assert!(c.iter().any(|m| m.id == "canary-1b-v2" && m.engine == "canary"));
    }


    #[test]
    fn parses_timestamps_and_duration() {
        assert_eq!(parse_timestamp("00:01:23.456").unwrap(), 83.456);
        assert_eq!(parse_total_seconds("processing 'x.wav' (12345 samples, 12.3 sec), 4 threads"), Some(12.3));
    }

    #[test]
    fn rejects_bad_timestamps() {
        assert_eq!(parse_timestamp("not-a-time"), None);
        assert_eq!(parse_timestamp("00:01"), None);
        assert_eq!(parse_total_seconds("no duration here"), None);
    }

    #[test]
    fn engine_model_pairs_must_match() {
        assert!(validate_engine_model("whisper", "base.en").is_ok());
        assert!(validate_engine_model("parakeet", "parakeet-tdt-0.6b-v2").is_ok());
        assert!(validate_engine_model("canary", "canary-1b-v2").is_ok());
        assert!(validate_engine_model("parakeet", "base.en").is_err());
        assert!(validate_engine_model("whisper", "parakeet-tdt-0.6b-v2").is_err());
        assert!(validate_engine_model("bogus", "x").is_err());
    }

    #[test]
    fn enabled_exts_follow_settings() {
        let mut s = Settings::default();
        assert_eq!(enabled_output_exts(&s), vec!["txt", "vtt", "srt"]);
        s.output_json = true;
        s.output_vtt = false;
        assert_eq!(enabled_output_exts(&s), vec!["txt", "srt", "json"]);
    }

    #[test]
    fn settings_roundtrip_and_corrupt_fallback() {
        let dir = std::env::temp_dir().join(format!("vid2txt-test-{}", std::process::id()));
        let path = dir.join("settings.json");
        let mut s = Settings::default();
        s.threads = 8;
        s.engine = "parakeet".into();
        store_settings(&path, &s).unwrap();
        assert_eq!(load_settings(&path).threads, 8);
        fs::write(&path, "{not json").unwrap();
        assert_eq!(load_settings(&path), Settings::default());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn whisper_args_reflect_every_setting() {
        let s = Settings::default();
        let args = whisper_args(&s, &PathBuf::from("m.bin"), &PathBuf::from("x.wav"), &PathBuf::from("out")).unwrap();
        assert!(args.contains(&"-otxt".to_string()));
        assert!(args.contains(&"-ovtt".to_string()));
        assert!(args.contains(&"-osrt".to_string()));
        assert!(!args.contains(&"-oj".to_string()));
        assert!(!args.contains(&"-ng".to_string())); // gpu defaults true
        assert!(args.contains(&"-fa".to_string()));  // flash attention on gpu
        assert!(!args.contains(&"-tr".to_string()));
        assert_eq!(args[args.iter().position(|a| a == "-t").unwrap() + 1], "4");
        assert_eq!(args[args.iter().position(|a| a == "-p").unwrap() + 1], "1");

        let mut s = Settings::default();
        s.output_txt = false; s.output_json = true; s.word_timestamps = true;
        s.gpu = false; s.translate = true; s.initial_prompt = "hello".into();
        s.threads = 8; s.processors = 2; s.language = "de".into();
        let args = whisper_args(&s, &PathBuf::from("m.bin"), &PathBuf::from("x.wav"), &PathBuf::from("out")).unwrap();
        assert!(!args.contains(&"-otxt".to_string()));
        assert!(args.contains(&"-ojf".to_string())); // word_timestamps + json
        assert!(args.contains(&"-ng".to_string()));
        assert!(!args.contains(&"-fa".to_string())); // gpu off
        assert!(args.contains(&"-tr".to_string()));
        assert_eq!(args[args.iter().position(|a| a == "--prompt").unwrap() + 1], "hello");
        assert_eq!(args[args.iter().position(|a| a == "-t").unwrap() + 1], "8");
        assert_eq!(args[args.iter().position(|a| a == "-l").unwrap() + 1], "de");

        let mut s = Settings::default();
        s.output_txt = false; s.output_vtt = false; s.output_srt = false; s.output_json = false;
        assert!(whisper_args(&s, &PathBuf::from("m"), &PathBuf::from("w"), &PathBuf::from("o")).is_err());
    }

    #[test]
    fn en_only_models_include_quantized_variants() {
        assert!(is_en_only_model("base.en"));
        assert!(is_en_only_model("tiny.en-q8_0"));
        assert!(is_en_only_model("medium.en-q5_0"));
        assert!(!is_en_only_model("base"));
        assert!(!is_en_only_model("large-v3-turbo-q5_0"));
    }

    #[test]
    fn nemo_stage_lines_become_status_text() {
        assert_eq!(nemo_stage_message("@@STAGE@@ Loading model").as_deref(), Some("Loading model"));
        assert_eq!(nemo_stage_message("@@DOWNLOAD@@ 1200000000 6358958080").as_deref(), Some("Downloading model 1.2 / 6.4 GB"));
        assert_eq!(nemo_stage_message("@@DOWNLOAD@@ junk"), None);
        assert_eq!(nemo_stage_message("[00:00:00.000 --> 00:00:01.000]   hi"), None);
    }

    #[test]
    fn nested_uv_is_recovered() {
        let unique = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos();
        let dir = std::env::temp_dir().join(format!("vid2txt-uv-test-{}-{unique}", std::process::id()));
        let nested = dir.join("uv-aarch64-apple-darwin");
        fs::create_dir_all(&nested).unwrap();
        fs::write(nested.join("uv"), "#!/bin/sh\n").unwrap();
        let uv_bin = dir.join("uv");
        assert!(recover_nested_uv(&dir, &uv_bin).unwrap());
        assert!(uv_bin.exists());
        assert!(!nested.join("uv").exists());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn nemo_python_finds_venv_via_exe_ancestors() {
        // Regression: launching from a shortcut/installer used to miss
        // .nemo-venv because only the working directory was checked.
        // The test binary lives under src-tauri/target/debug/deps, so
        // the ancestor walk must reach the repo root. Only meaningful
        // on a machine with a dev .nemo-venv (CI checkouts don't have
        // one — it is gitignored); skip there instead of failing.
        let mut has_venv = std::env::current_exe().ok().and_then(|e| e.parent().map(|d| d.to_path_buf()));
        let mut found = false;
        while let Some(d) = has_venv {
            if venv_python(&d).is_some() { found = true; break; }
            has_venv = d.parent().map(|p| p.to_path_buf());
        }
        if !found { return; }
        let p = nemo_python(None);
        assert!(p.exists(), "expected a .nemo-venv python, got {p:?}");
        assert!(p.to_string_lossy().contains(".nemo-venv"), "got {p:?}");
    }

    #[test]
    fn settings_without_models_dir_still_parse() {
        // Settings files saved before models_dir existed must not fall
        // back to defaults (serde(default) on the new field).
        let raw = r#"{"engine":"whisper","model_id":"base.en","language":"en","threads":8,"processors":1,"gpu":true,"translate":false,"initial_prompt":"","output_txt":true,"output_vtt":true,"output_srt":true,"output_json":false,"word_timestamps":false,"output_dir":null,"overwrite":false,"keep_temp":false,"auto_update":true}"#;
        let s: Settings = serde_json::from_str(raw).unwrap();
        assert_eq!(s.threads, 8);
        assert_eq!(s.models_dir, None);
        assert!(s.history_enabled);
    }

    #[test]
    fn catalog_ids_are_unique_and_nvidia_have_no_url() {
        let c = catalog();
        let mut ids: Vec<&str> = c.iter().map(|m| m.id.as_str()).collect();
        ids.sort_unstable();
        ids.dedup();
        assert_eq!(ids.len(), c.len());
        assert!(c.iter().filter(|m| m.engine != "whisper").all(|m| m.url.is_none()));
    }
}
