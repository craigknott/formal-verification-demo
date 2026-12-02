import assert from "node:assert/strict";
import { describe, test } from "node:test";
import fc from "fast-check";
import { splitCents } from "../src/split.ts";

const inputs = fc.record({
  total: fc.integer({ min: 0, max: 10_000_000 }),
  parts: fc.integer({ min: 1, max: 500 }),
});

describe("splitCents", () => {
  test("gives the extra cents to the first parts", () => {
    assert.deepEqual(splitCents(1_000, 3), [334, 333, 333]);
    assert.deepEqual(splitCents(2, 4), [1, 1, 0, 0]);
  });

  test("P1: the parts add up to the total", () => {
    fc.assert(
      fc.property(inputs, ({ total, parts }) => {
        const split = splitCents(total, parts);
        assert.equal(split.length, parts);
        assert.equal(
          split.reduce((sum, part) => sum + part, 0),
          total,
        );
      }),
    );
  });

  test("P2: any two parts differ by at most one cent", () => {
    fc.assert(
      fc.property(inputs, ({ total, parts }) => {
        const split = splitCents(total, parts);
        assert.ok(Math.max(...split) - Math.min(...split) <= 1);
      }),
    );
  });

  test("rejects inputs outside the domain", () => {
    assert.throws(() => splitCents(-1, 2), RangeError);
    assert.throws(() => splitCents(1.5, 2), RangeError);
    assert.throws(() => splitCents(10, 0), RangeError);
  });
});
