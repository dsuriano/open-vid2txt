import { describe, it, expect } from "vitest";
import { defaultSettings, fileTypes, formatDuration, languages, isValidFile } from "./shared";

describe("defaults", () => {
  it("is whisper base.en English with txt/vtt/srt", () => {
    expect(defaultSettings.engine).toBe("whisper");
    expect(defaultSettings.model_id).toBe("base.en-q8_0");
    expect(defaultSettings.language).toBe("en");
    expect(defaultSettings.output_txt).toBe(true);
    expect(defaultSettings.output_vtt).toBe(true);
    expect(defaultSettings.output_srt).toBe(true);
    expect(defaultSettings.output_json).toBe(false);
  });
});

describe("fileTypes", () => {
  it("includes the documented video/audio extensions", () => {
    for (const ext of ["mp4", "mov", "wmv", "mkv", "avi", "flv", "wav", "mp3", "m4a"]) {
      expect(fileTypes).toContain(ext);
    }
    expect(new Set(fileTypes).size).toBe(fileTypes.length);
  });
});

describe("isValidFile", () => {
  it("accepts supported extensions, case-insensitive", () => {
    expect(isValidFile("C:\\v\\jfk.mp4")).toBe(true);
    expect(isValidFile("clip.MP3")).toBe(true);
    expect(isValidFile("/x/a.wav")).toBe(true);
  });
  it("rejects unsupported or extensionless files", () => {
    expect(isValidFile("notes.txt")).toBe(false);
    expect(isValidFile("no-extension")).toBe(false);
    expect(isValidFile("")).toBe(false);
  });
});

describe("formatDuration", () => {
  it("formats seconds, minutes and hours", () => {
    expect(formatDuration(42)).toBe("42s");
    expect(formatDuration(75)).toBe("1m 15s");
    expect(formatDuration(3725)).toBe("1h 02m 05s");
    expect(formatDuration(59.6)).toBe("1m 00s");
  });
});

describe("languages", () => {
  it("has unique codes including auto and en", () => {
    const codes = languages.map((l) => l.code);
    expect(new Set(codes).size).toBe(codes.length);
    expect(codes).toContain("auto");
    expect(codes).toContain("en");
    expect(languages.length).toBeGreaterThan(50);
  });
});
