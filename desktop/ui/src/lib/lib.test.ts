import { describe, expect, it } from "vitest";
import { camelotToMusical, musicalToCamelot, plural, bytes, duration } from "./format";
import { DEFAULT_PREFS, inkFor, normalise } from "./prefs";
import { cleanRuleSet } from "./rules";
import { gainFor } from "../components/Compare";
import { flatten } from "../pages/Crates";
import { filtersToRules } from "../pages/Library";
import type { Crate, FieldInfo } from "./types";

const fields: FieldInfo[] = [
  { id: "genre", label: "Genre", type: "text" },
  { id: "bpm", label: "BPM", type: "number" },
];

describe("prefs", () => {
  it("normalises bad saved values", () => {
    const p = normalise({ accent: "red", sideWidth: 5, sideMode: "weird" as never, columns: ["bogus"] });
    expect(p.accent).toBe(DEFAULT_PREFS.accent);
    expect(p.sideWidth).toBe(280);
    expect(p.sideMode).toBe("open");
    expect(p.columns[0]).toBe("title");
  });
  it("picks readable ink for accents", () => {
    expect(inkFor("#ffffff")).not.toBe(inkFor("#000000"));
  });
});

describe("format", () => {
  it("formats", () => {
    expect(plural(1, "track")).toBe("1 track");
    expect(plural(2, "track")).toBe("2 tracks");
    expect(duration(61000)).toMatch(/1:01/);
    expect(bytes(2048)).toMatch(/KB/);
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
  it("turns library filters into rules", () => {
    const r = filtersToRules({ genre: "House", bpmMin: "120" })!;
    expect(r.rules).toHaveLength(2);
    expect(filtersToRules({})).toBeNull();
  });
});

describe("loudness matching", () => {
  it("only ever turns the louder copy down", () => {
    expect(gainFor([-8, -14], 0)).toBeCloseTo(Math.pow(10, -6 / 20));
    expect(gainFor([-8, -14], 1)).toBe(1);
    expect(gainFor([null, -14], 0)).toBe(1);
  });
});

describe("crate tree", () => {
  const c = (id: number, name: string, parent_id: number | null): Crate => ({ id, name, kind: "manual", color: null, category: null, parent_id, sort_order: 0, rules: null, track_count: 0 });
  it("nests, sorts and collapses; orphans go to the top", () => {
    const list = [c(1, "B", null), c(2, "A", null), c(3, "child", 1), c(4, "orphan", 99)];
    expect(flatten(list, new Set()).map((x) => `${x.c.name}:${x.depth}`)).toEqual(["A:0", "B:0", "child:1", "orphan:0"]);
    expect(flatten(list, new Set([1])).map((x) => x.c.name)).toEqual(["A", "B", "orphan"]);
  });
});
