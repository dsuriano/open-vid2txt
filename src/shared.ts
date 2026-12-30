export interface Settings {
  engine: string;
  model_id: string;
  language: string;
  threads: number;
  processors: number;
  gpu: boolean;
  translate: boolean;
  initial_prompt: string;
  output_txt: boolean;
  output_vtt: boolean;
  output_srt: boolean;
  output_json: boolean;
  word_timestamps: boolean;
  output_dir: string | null;
  models_dir: string | null;
  overwrite: boolean;
  keep_temp: boolean;
  auto_update: boolean;
  history_enabled: boolean;
}

export interface ModelInfo {
  id: string;
  engine: string;
  name: string;
  size_mb: number;
  ram_mb: number;
  languages: string;
  quantized: boolean;
  available: boolean;
  url: string | null;
  sha256: string | null;
}

export interface HistoryEntry {
  path: string;
  engine: string;
  model_id: string;
  language: string;
  status: string;
  finished_at: string;
  outputs: string[];
  duration_secs: number | null;
}

export interface JobResult {
  path: string;
  status: string;
  error: string | null;
  outputs: string[];
  duration_secs: number | null;
}

/** 42 -> "42s", 75 -> "1m 15s", 3725 -> "1h 02m 05s". */
export function formatDuration(secs: number): string {
  const s = Math.max(0, Math.round(secs));
  const pad = (n: number) => String(n).padStart(2, "0");
  if (s < 60) return `${s}s`;
  if (s < 3600) return `${Math.floor(s / 60)}m ${pad(s % 60)}s`;
  return `${Math.floor(s / 3600)}h ${pad(Math.floor(s / 60) % 60)}m ${pad(s % 60)}s`;
}

export const defaultSettings: Settings = {
  engine: "whisper",
  model_id: "base.en-q8_0",
  language: "en",
  threads: 4,
  processors: 1,
  gpu: true,
  translate: false,
  initial_prompt: "",
  output_txt: true,
  output_vtt: true,
  output_srt: true,
  output_json: false,
  word_timestamps: false,
  output_dir: null,
  models_dir: null,
  overwrite: false,
  keep_temp: false,
  auto_update: true,
  history_enabled: true,
};

export const fileTypes = ["mp4", "mov", "wmv", "mkv", "avi", "flv", "wav", "mp3", "m4a"];

export function isValidFile(path: string): boolean {
  return fileTypes.includes(path.split(".").pop()?.toLowerCase() ?? "");
}

// Whisper language codes (all). "auto" = auto-detect.
export const languages: { code: string; label: string }[] = [
  { code: "auto", label: "Auto-detect" },
  { code: "en", label: "English" },
  { code: "es", label: "Spanish" },
  { code: "fr", label: "French" },
  { code: "de", label: "German" },
  { code: "it", label: "Italian" },
  { code: "pt", label: "Portuguese" },
  { code: "nl", label: "Dutch" },
  { code: "ja", label: "Japanese" },
  { code: "ko", label: "Korean" },
  { code: "zh", label: "Chinese" },
  { code: "ru", label: "Russian" },
  { code: "ar", label: "Arabic" },
  { code: "hi", label: "Hindi" },
  { code: "tr", label: "Turkish" },
  { code: "pl", label: "Polish" },
  { code: "uk", label: "Ukrainian" },
  { code: "sv", label: "Swedish" },
  { code: "da", label: "Danish" },
  { code: "fi", label: "Finnish" },
  { code: "no", label: "Norwegian" },
  { code: "cs", label: "Czech" },
  { code: "el", label: "Greek" },
  { code: "he", label: "Hebrew" },
  { code: "id", label: "Indonesian" },
  { code: "th", label: "Thai" },
  { code: "vi", label: "Vietnamese" },
  { code: "hu", label: "Hungarian" },
  { code: "ro", label: "Romanian" },
  { code: "bg", label: "Bulgarian" },
  { code: "hr", label: "Croatian" },
  { code: "sr", label: "Serbian" },
  { code: "sk", label: "Slovak" },
  { code: "sl", label: "Slovenian" },
  { code: "ca", label: "Catalan" },
  { code: "gl", label: "Galician" },
  { code: "eu", label: "Basque" },
  { code: "cy", label: "Welsh" },
  { code: "fa", label: "Persian" },
  { code: "ur", label: "Urdu" },
  { code: "bn", label: "Bengali" },
  { code: "ta", label: "Tamil" },
  { code: "te", label: "Telugu" },
  { code: "ml", label: "Malayalam" },
  { code: "gu", label: "Gujarati" },
  { code: "pa", label: "Punjabi" },
  { code: "mr", label: "Marathi" },
  { code: "kn", label: "Kannada" },
  { code: "am", label: "Amharic" },
  { code: "az", label: "Azerbaijani" },
  { code: "be", label: "Belarusian" },
  { code: "bs", label: "Bosnian" },
  { code: "et", label: "Estonian" },
  { code: "ka", label: "Georgian" },
  { code: "kk", label: "Kazakh" },
  { code: "ky", label: "Kyrgyz" },
  { code: "lb", label: "Luxembourgish" },
  { code: "lt", label: "Lithuanian" },
  { code: "lv", label: "Latvian" },
  { code: "mk", label: "Macedonian" },
  { code: "mn", label: "Mongolian" },
  { code: "ms", label: "Malay" },
  { code: "my", label: "Burmese" },
  { code: "ne", label: "Nepali" },
  { code: "oc", label: "Occitan" },
  { code: "ps", label: "Pashto" },
  { code: "qu", label: "Quechua" },
  { code: "rw", label: "Kinyarwanda" },
  { code: "sa", label: "Sanskrit" },
  { code: "sd", label: "Sindhi" },
  { code: "si", label: "Sinhala" },
  { code: "so", label: "Somali" },
  { code: "sq", label: "Albanian" },
  { code: "su", label: "Sundanese" },
  { code: "sw", label: "Swahili" },
  { code: "tg", label: "Tajik" },
  { code: "tl", label: "Tagalog" },
  { code: "tn", label: "Tswana" },
  { code: "uz", label: "Uzbek" },
  { code: "vo", label: "Volapük" },
  { code: "yi", label: "Yiddish" },
  { code: "yo", label: "Yoruba" },
  { code: "yue", label: "Cantonese" },
];
