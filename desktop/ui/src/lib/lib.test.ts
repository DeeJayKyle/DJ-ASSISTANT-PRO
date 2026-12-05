import { describe, expect, it } from "vitest";
import { bytes, camelotToMusical, duration, musicalToCamelot, plural, sourceNames } from "./format";
import { cleanRuleSet } from "./rules";
import { luminance } from "./state";
import type { FieldInfo } from "./types";

const fields: FieldInfo[] = [
  { id: "genre", label: "Genre", type: "text" },
  { id: "bpm", label: "BPM", type: "number" },
];

describe("format", () => {
  it("formats", () => {
    expect(plural(1, "track")).toBe("1 track");
    expect(plural(2, "track")).toBe("2 tracks");
    expect(duration(61000)).toMatch(/1:01/);
    expect(bytes(2048)).toMatch(/KB/);
  });
  it("lists sources in plain English", () => {
    expect(sourceNames([])).toBe("");
    expect(sourceNames(["Deezer"])).toBe("Deezer");
    expect(sourceNames(["Deezer", "Spotify"])).toBe("Deezer and Spotify");
    expect(sourceNames(["This computer", "Deezer", "Spotify"])).toBe("This computer, Deezer and Spotify");
  });
  it("converts keys both ways", () => {
    expect(camelotToMusical("8A")).toBe("Am");
    expect(musicalToCamelot("Am")).toBe("8A");
  });
});

describe("rules", () => {
  it("drops incomplete rules and keeps ranges", () => {
    expect(cleanRuleSet({ match: "all", rules: [{ kind: "condition", field: "genre", op: "contains", value: "" }] }, fields)).toBeNull();
    const r = cleanRuleSet({ match: "all", rules: [{ kind: "condition", field: "bpm", op: "between", value: ["120", "128"] }] }, fields)!;
    expect(r.rules).toHaveLength(1);
  });
});

describe("theme", () => {
  it("picks readable text on the accent as 2.x does", () => {
    expect(luminance("#FFFFFF")).toBeCloseTo(1);
    expect(luminance("#000000")).toBeCloseTo(0);
    expect(luminance("#3DDBB0")).toBeGreaterThan(0.4);
  });
});
