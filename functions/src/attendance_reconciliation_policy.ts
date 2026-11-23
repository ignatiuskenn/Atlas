/* eslint-disable require-jsdoc */
import {Timestamp} from "firebase-admin/firestore";

const derived = new Set([
  "attendanceStatus", "servicePoints", "appliedStatus",
  "appliedServicePoints", "studentTotalsApplied", "pointsFinalized",
  "pointsFinalizedAt", "updatedAt",
]);

export function isReconciliationOutput(
  before: Record<string, unknown> | undefined,
  after: Record<string, unknown> | undefined,
  calculatedStatus: string
): boolean {
  if (!before || !after || after.studentTotalsApplied !== true) return false;
  const changed = Object.keys({...before, ...after}).filter((key) => {
    const old = before[key];
    const next = after[key];
    return old instanceof Timestamp && next instanceof Timestamp ?
      !old.isEqual(next) : old !== next;
  });
  // An updatedAt-only write is deliberately NOT skipped: event closure and
  // service-point edits use such writes to request a recalculation.
  return changed.some((key) => key !== "updatedAt" && derived.has(key)) &&
    changed.every((key) => derived.has(key)) &&
    after.appliedStatus === calculatedStatus &&
    after.attendanceStatus === after.appliedStatus &&
    after.servicePoints === after.appliedServicePoints;
}
